//! Invitation issuance, status and revocation.

use super::{MAX_ADMIN_PAGE_OFFSET, parse_page_number};
use crate::instance_roles::{
    InstanceCapability as Capability, InstanceRole, require_instance_capability_read_tx,
    require_instance_capability_write_tx,
};
use crate::{ApiError, AppState, account_names::AccountNames, audit, auth};
use axum::{
    Json,
    extract::{Path, Query, State, rejection::JsonRejection},
    http::{HeaderMap, StatusCode},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::Row;
use uuid::Uuid;

const DEFAULT_ADMIN_INVITATION_PAGE_SIZE: u32 = 50;
const MAX_ADMIN_INVITATION_PAGE_SIZE: u32 = 100;

#[derive(Debug, Deserialize)]
pub struct AdminAccountInvitationListQuery {
    limit: Option<String>,
    offset: Option<String>,
    /// Asks for `issued_by`; clients that predate it reject unknown keys.
    with_issuer: Option<bool>,
    /// Asks for `email`, for the same reason.
    with_email: Option<bool>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CreateAdminAccountInvitationRequest {
    username: String,
    /// The account's email, a second name to sign in with; null for none.
    /// The answer repeats it only when the key was sent.
    #[serde(default, deserialize_with = "deserialize_sent")]
    email: Option<Option<String>>,
    #[serde(default, deserialize_with = "deserialize_account_invitation_ttl")]
    expires_in_seconds: Option<i64>,
    /// Optional explicit credential-visibility mode for the invited account;
    /// null or absent uses the instance default at registration.
    #[serde(default)]
    credential_visibility: Option<crate::credential_visibility::CredentialVisibility>,
}

/// Tells a null that was sent from a key that was not.
fn deserialize_sent<'de, D>(deserializer: D) -> Result<Option<Option<String>>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Option::<String>::deserialize(deserializer).map(Some)
}

fn deserialize_account_invitation_ttl<'de, D>(deserializer: D) -> Result<Option<i64>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    i64::deserialize(deserializer).map(Some)
}

pub async fn list_account_invitations(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<AdminAccountInvitationListQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = crate::business::principal(&state, &headers).await?;
    let limit = parse_page_number(
        query.limit.as_deref(),
        DEFAULT_ADMIN_INVITATION_PAGE_SIZE,
        1,
        MAX_ADMIN_INVITATION_PAGE_SIZE,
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
            crate::pg_admin_invitations::list_account_invitations(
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
    let total: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM account_invitations")
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let rows = sqlx::query(
        "SELECT invitation_id,i.username AS username,i.email AS email,i.created_at AS created_at,expires_at,consumed_at,\
         revoked_at,i.credential_visibility AS credential_visibility,u.username AS issued_by \
         FROM account_invitations i LEFT JOIN users u ON u.user_id=i.created_by \
         ORDER BY i.created_at DESC,invitation_id DESC LIMIT ? OFFSET ?",
    )
    .bind(i64::from(limit))
    .bind(i64::from(offset))
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let now = chrono::Utc::now();
    let mut invitations = Vec::with_capacity(rows.len());
    for row in rows {
        let invitation_id: String = row.get("invitation_id");
        let username: String = row.get("username");
        let created_at: String = row.get("created_at");
        let expires_at: String = row.get("expires_at");
        let consumed_at: Option<String> = row.get("consumed_at");
        let revoked_at: Option<String> = row.get("revoked_at");
        let credential_visibility: Option<String> = row.get("credential_visibility");
        let status = account_invitation_status(
            &expires_at,
            consumed_at.as_deref(),
            revoked_at.as_deref(),
            now,
        )?;
        let mut invitation = json!({
            "invitation_id": invitation_id,
            "username": username,
            "created_at": created_at,
            "expires_at": expires_at,
            "status": status,
            "credential_visibility": credential_visibility,
        });
        if query.with_issuer == Some(true) {
            invitation["issued_by"] = json!(row.get::<Option<String>, _>("issued_by"));
        }
        if query.with_email == Some(true) {
            invitation["email"] = json!(row.get::<Option<String>, _>("email"));
        }
        invitations.push(invitation);
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "invitations": invitations,
        "total": total,
        "limit": limit,
        "offset": offset,
    })))
}

pub async fn create_account_invitation(
    State(state): State<AppState>,
    headers: HeaderMap,
    request: Result<Json<CreateAdminAccountInvitationRequest>, JsonRejection>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    let user = crate::business::principal(&state, &headers).await?;
    let Json(request) = request.map_err(|_| {
        ApiError::bad_request(
            "INVALID_ACCOUNT_INVITATION",
            "request body must contain username, an optional email, an optional integer \
             expires_in_seconds and an optional credential_visibility of private, admin_visible or null",
        )
    })?;
    let names = AccountNames::new(
        &request.username,
        request.email.as_ref().and_then(Option::as_deref),
    )?;
    let lifetime = request
        .expires_in_seconds
        .unwrap_or(auth::ACCOUNT_INVITATION_DEFAULT_SECONDS);
    if !(auth::ACCOUNT_INVITATION_MIN_SECONDS..=auth::ACCOUNT_INVITATION_MAX_SECONDS)
        .contains(&lifetime)
    {
        return Err(ApiError::bad_request(
            "INVALID_INVITATION_TTL",
            "account invitation lifetime must be between 60 and 2592000 seconds",
        ));
    }

    if state.pg_sync_only {
        if request.credential_visibility.is_some() {
            return Err(crate::credential_visibility::pg_unsupported());
        }
        if request.email.is_some() {
            return Err(crate::account_names::unavailable());
        }
        let body = crate::pg_admin_invitations::create_account_invitation(
            &state,
            &user,
            &state.config.admin_usernames,
            &names.username,
            lifetime,
        )
        .await?;
        return Ok((StatusCode::CREATED, Json(body)));
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    // Acquire SQLite's writer reservation before rechecking the admin session,
    // device and allowlist in this transaction. This orders issuance and
    // superseding against registration, revoke and administrator revocation.
    sqlx::query("UPDATE instance_meta SET id=id WHERE id=1")
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, Capability::AccountsWrite)
            .await?;
    // Whoever holds the token sets the password, so only root may invite a
    // root username.
    if actor != InstanceRole::Root && names.include_root(&state) {
        return Err(crate::instance_roles::role_protected());
    }
    // Who can see credentials is root's decision, for a new account as well.
    if actor != InstanceRole::Root && request.credential_visibility.is_some() {
        return Err(ApiError::forbidden(
            "INSTANCE_ADMIN_REQUIRED",
            "only a root administrator chooses the credential visibility of an account",
        ));
    }

    let user_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users")
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let setup_consumed: Option<String> =
        sqlx::query_scalar("SELECT setup_consumed_at FROM instance_meta WHERE id=1")
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    if user_count == 0 || setup_consumed.is_none() {
        return Err(ApiError::conflict(
            "SETUP_REQUIRED",
            "complete initial bootstrap before issuing account invitations",
        ));
    }
    names.require_free_tx(&mut tx, None).await?;

    let now = chrono::Utc::now();
    let created_at = now.to_rfc3339();
    let expires_at = (now + chrono::Duration::seconds(lifetime)).to_rfc3339();
    let superseded = names
        .supersede_invitations_tx(&mut tx, &state, &created_at, actor == InstanceRole::Root)
        .await?;
    for old_invitation_id in superseded {
        audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            "instance.account_invitation_revoked",
            "account_invitation",
            Some(&old_invitation_id),
            now.timestamp(),
        )
        .await?;
    }

    let token = auth::random_token();
    let token_hash = crate::sha256_hex(token.as_bytes());
    let invitation_id = Uuid::new_v4().to_string();
    let credential_visibility = request
        .credential_visibility
        .map(crate::credential_visibility::CredentialVisibility::as_str);
    sqlx::query(
        "INSERT INTO account_invitations(invitation_id,token_hash,username,email,created_at,expires_at,\
         credential_visibility,created_by) VALUES(?,?,?,?,?,?,?,?)",
    )
    .bind(&invitation_id)
    .bind(token_hash)
    .bind(&names.username)
    .bind(&names.email)
    .bind(&created_at)
    .bind(&expires_at)
    .bind(credential_visibility)
    .bind(&user.user_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "instance.account_invitation_issued",
        "account_invitation",
        Some(&invitation_id),
        now.timestamp(),
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    let mut invitation = json!({
        "invitation_id": invitation_id,
        "username": names.username,
        "created_at": created_at,
        "expires_at": expires_at,
        "token": token,
        "credential_visibility": credential_visibility,
    });
    if request.email.is_some() {
        invitation["email"] = json!(names.email);
    }
    Ok((
        StatusCode::CREATED,
        Json(json!({ "invitation": invitation })),
    ))
}

pub async fn revoke_account_invitation(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(invitation_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let user = crate::business::principal(&state, &headers).await?;
    validate_admin_account_invitation_id(&invitation_id)?;

    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_invitations::revoke_account_invitation(
                &state,
                &user,
                &state.config.admin_usernames,
                &invitation_id,
            )
            .await?,
        ));
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    sqlx::query("UPDATE instance_meta SET id=id WHERE id=1")
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, Capability::AccountsWrite)
            .await?;
    if actor != InstanceRole::Root {
        let invited: Option<String> =
            sqlx::query_scalar("SELECT username FROM account_invitations WHERE invitation_id=?")
                .bind(&invitation_id)
                .fetch_optional(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
        if invited.is_some_and(|name| state.config.is_instance_admin(&name)) {
            return Err(crate::instance_roles::role_protected());
        }
    }
    let row = sqlx::query(
        "SELECT expires_at,consumed_at,revoked_at FROM account_invitations WHERE invitation_id=?",
    )
    .bind(&invitation_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(ApiError::not_found)?;
    let expires_at: String = row.get("expires_at");
    let consumed_at: Option<String> = row.get("consumed_at");
    let revoked_at: Option<String> = row.get("revoked_at");
    let now = chrono::Utc::now();

    if let Some(revoked_at) = revoked_at {
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok(Json(json!({
            "invitation_id": invitation_id,
            "status": "revoked",
            "revoked_at": revoked_at,
        })));
    }
    if account_invitation_status(&expires_at, consumed_at.as_deref(), None, now)? != "pending" {
        return Err(ApiError::conflict(
            "ACCOUNT_INVITATION_NOT_PENDING",
            "only a pending account invitation can be revoked",
        ));
    }

    let revoked_at = now.to_rfc3339();
    let updated = sqlx::query(
        "UPDATE account_invitations SET revoked_at=? \
         WHERE invitation_id=? AND consumed_at IS NULL AND revoked_at IS NULL AND expires_at>?",
    )
    .bind(&revoked_at)
    .bind(&invitation_id)
    .bind(&revoked_at)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::conflict(
            "ACCOUNT_INVITATION_NOT_PENDING",
            "only a pending account invitation can be revoked",
        ));
    }
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "instance.account_invitation_revoked",
        "account_invitation",
        Some(&invitation_id),
        now.timestamp(),
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "invitation_id": invitation_id,
        "status": "revoked",
        "revoked_at": revoked_at,
    })))
}

fn account_invitation_status(
    expires_at: &str,
    consumed_at: Option<&str>,
    revoked_at: Option<&str>,
    now: chrono::DateTime<chrono::Utc>,
) -> Result<&'static str, ApiError> {
    if consumed_at.is_some() {
        return Ok("consumed");
    }
    if revoked_at.is_some() {
        return Ok("revoked");
    }
    let expires = chrono::DateTime::parse_from_rfc3339(expires_at)
        .map_err(|_| ApiError::internal("stored account invitation expiry is invalid"))?
        .with_timezone(&chrono::Utc);
    if expires <= now {
        Ok("expired")
    } else {
        Ok("pending")
    }
}

fn validate_admin_account_invitation_id(invitation_id: &str) -> Result<(), ApiError> {
    let parsed = Uuid::parse_str(invitation_id)
        .map_err(|_| ApiError::bad_request("INVALID_INVITATION_ID", "invitation id is invalid"))?;
    if parsed.to_string() != invitation_id {
        return Err(ApiError::bad_request(
            "INVALID_INVITATION_ID",
            "invitation id must use canonical lowercase UUID format",
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn account_invitation_request_is_strict_and_status_precedence_is_stable() {
        let request: super::CreateAdminAccountInvitationRequest =
            serde_json::from_value(serde_json::json!({
                "username": "person@example.test",
                "expires_in_seconds": 60,
            }))
            .unwrap();
        assert_eq!(request.username, "person@example.test");
        assert_eq!(request.expires_in_seconds, Some(60));
        let default_ttl: super::CreateAdminAccountInvitationRequest =
            serde_json::from_value(serde_json::json!({"username": "person@example.test"})).unwrap();
        assert_eq!(default_ttl.expires_in_seconds, None);
        for malformed in [
            serde_json::json!({"username": "person@example.test", "unknown": true}),
            serde_json::json!({"username": "person@example.test", "expires_in_seconds": "60"}),
            serde_json::json!({"username": "person@example.test", "expires_in_seconds": 60.5}),
            serde_json::json!({"username": "person@example.test", "expires_in_seconds": null}),
            serde_json::json!({"expires_in_seconds": 60}),
        ] {
            assert!(
                serde_json::from_value::<super::CreateAdminAccountInvitationRequest>(malformed)
                    .is_err()
            );
        }

        let now = chrono::DateTime::<chrono::Utc>::from_timestamp(1_800_000_000, 0).unwrap();
        let future = (now + chrono::Duration::seconds(60)).to_rfc3339();
        let past = (now - chrono::Duration::seconds(60)).to_rfc3339();
        assert_eq!(
            super::account_invitation_status(&future, None, None, now).unwrap(),
            "pending"
        );
        assert_eq!(
            super::account_invitation_status(&past, None, None, now).unwrap(),
            "expired"
        );
        assert_eq!(
            super::account_invitation_status(&future, Some("consumed"), None, now).unwrap(),
            "consumed"
        );
        assert_eq!(
            super::account_invitation_status(&past, None, Some("revoked"), now).unwrap(),
            "revoked"
        );
        assert_eq!(
            super::account_invitation_status(&future, Some("consumed"), Some("revoked"), now,)
                .unwrap(),
            "consumed"
        );
        assert!(super::account_invitation_status("invalid", None, None, now).is_err());
    }
}
