//! Code mode delegates the reset to an enrolled device. Direct mode commits
//! a password chosen by the administrator. Until the user changes it, the
//! password works only with proof from an existing device (see auth.rs).
use std::net::SocketAddr;

use axum::{
    Extension, Json, Router,
    extract::{ConnectInfo, Path, State, rejection::JsonRejection},
    http::{HeaderMap, header},
    routing::post,
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use chrono::Utc;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::{Sqlite, Transaction};

use crate::{
    ApiError, AppState, audit, auth,
    instance_roles::{self, InstanceCapability::AccountsWrite, InstanceRole},
    jcs, now_rfc3339, sha256_hex,
};

pub(crate) const CAPABILITY: &str = "admin_password_reset_v1";
pub(crate) const DIRECT_CAPABILITY: &str = "admin_set_password_v1";
const TTL_SECONDS: i64 = 900;

pub(crate) fn routes(direct: bool) -> Router<AppState> {
    let router = Router::new().route(
        "/api/v1/admin/accounts/{user_id}/password-reset",
        post(admin_reset),
    );
    if direct {
        router
    } else {
        router.route("/api/v1/auth/password-reset", post(complete))
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AdminReset {
    login_verifier: String,
    credentials: Option<Credentials>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Credentials {
    new_kdf: auth::KdfParams,
    new_login_verifier: String,
    account_key_envelope: Value,
}

struct PreparedPassword {
    hash: String,
    salt: String,
    kdf: String,
    envelope: String,
}

fn prepare_password(
    kdf: &auth::KdfParams,
    verifier: &str,
    envelope: &Value,
) -> Result<PreparedPassword, ApiError> {
    auth::validate_kdf(kdf)?;
    let encoded = auth::ensure_rewrapped_account_envelope(envelope)?;
    crate::password_keyring::validate_wrap(envelope)?;
    let (hash, salt) = auth::password_hash(verifier)?;
    Ok(PreparedPassword {
        hash,
        salt,
        kdf: serde_json::to_string(kdf).map_err(ApiError::internal)?,
        envelope: encoded,
    })
}

fn invalid() -> ApiError {
    ApiError::bad_request("INVALID_REQUEST", "invalid password reset request")
}

fn unsuitable_device() -> ApiError {
    ApiError::conflict(
        "RESET_DEVICE_REQUIRED",
        "use an enrolled device with all Vault keys",
    )
}

// The old account key also wraps recovery identities and escrow keys.
// These accounts need their existing recovery procedure instead.
async fn eligible(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    role: InstanceRole,
    id: &str,
) -> Result<i64, ApiError> {
    instance_roles::require_unprotected_target_tx(tx, state, role, id).await?;
    let row: Option<(String, i64, bool, bool, bool)> = sqlx::query_as(
        "SELECT u.username,c.credential_version,
         EXISTS(SELECT 1 FROM account_recovery WHERE user_id=u.user_id),
         EXISTS(SELECT 1 FROM credential_escrow_key_wraps WHERE user_id=u.user_id),
         EXISTS(SELECT 1 FROM devices WHERE user_id=u.user_id AND status='active')
         FROM users u JOIN auth_credentials c USING(user_id)
         WHERE u.user_id=? AND u.status='active'",
    )
    .bind(id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let (name, version, recovery, escrow, device) = row.ok_or_else(ApiError::not_found)?;
    if state.config.is_instance_admin(&name) || escrow {
        return Err(instance_roles::role_protected());
    }
    if recovery {
        return Err(ApiError::conflict(
            "RESET_USE_RECOVERY",
            "use the existing account recovery code",
        ));
    }
    if !device {
        return Err(unsuitable_device());
    }
    Ok(version)
}

async fn admin_reset(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<SocketAddr>>>,
    Path(id): Path<String>,
    body: Result<Json<AdminReset>, JsonRejection>,
) -> Result<impl axum::response::IntoResponse, ApiError> {
    if state.pg_sync_pool.is_some() {
        return Err(ApiError::not_found());
    }
    let user = auth::authenticate(&state, &headers).await?;
    super::validate_admin_user_id(&id)?;
    instance_roles::precheck_instance_capability(&state, &user.user_id, AccountsWrite).await?;
    super::reject_admin_self_target(&user.user_id, &id)?;
    let Json(body) = body.map_err(|_| invalid())?;
    // A stale client must not issue a code or silently choose another mode.
    if body.credentials.is_some() != state.admin_direct_password_reset {
        return Err(invalid());
    }
    let step = instance_roles::step_up(
        &state,
        &user,
        Some(&body.login_verifier),
        instance_roles::peer_address(peer),
    )
    .await?;
    if body
        .credentials
        .as_ref()
        .is_some_and(|c| c.new_kdf.parallelism != 1)
    {
        // The current clients only support single-lane Argon2id.
        return Err(ApiError::bad_request(
            "UNSUPPORTED_KDF",
            "unsupported parallelism",
        ));
    }
    let prepared = body
        .credentials
        .as_ref()
        .map(|c| prepare_password(&c.new_kdf, &c.new_login_verifier, &c.account_key_envelope))
        .transpose()?;
    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    let role =
        instance_roles::require_instance_capability_write_tx(&mut tx, &state, &user, AccountsWrite)
            .await?;
    step.confirm_tx(&mut tx, &user.user_id, true).await?;
    let version = eligible(&mut tx, &state, role, &id).await?;
    let now = Utc::now().timestamp();
    if let Some(password) = prepared {
        require_device_keys(&mut tx, &id, None).await?;
        replace_password(&mut tx, &id, password, true).await?;
        audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            "admin.password_set",
            "account",
            Some(&id),
            now,
        )
        .await?;
        audit::record_account_event_by_actor_tx(
            &mut tx,
            &state,
            &id,
            &user.user_id,
            "auth.password_set_by_admin",
            "account",
            Some(&id),
            now,
        )
        .await?;
        tx.commit().await.map_err(ApiError::internal)?;
        return Ok((
            [(header::CACHE_CONTROL, "no-store")],
            Json(json!({"account_id": id, "status": "reset"})),
        ));
    }
    let mut bytes = [0u8; 24];
    rand::rngs::OsRng.fill_bytes(&mut bytes);
    let code = URL_SAFE_NO_PAD.encode(bytes);
    sqlx::query(
        "INSERT INTO admin_password_resets(user_id,code_hash,issued_by,generation,credential_version,expires_at)
         VALUES(?,?,?,?,?,?) ON CONFLICT(user_id) DO UPDATE SET code_hash=excluded.code_hash,
         issued_by=excluded.issued_by,generation=excluded.generation,
         credential_version=excluded.credential_version,expires_at=excluded.expires_at",
    ).bind(&id).bind(sha256_hex(code.as_bytes())).bind(&user.user_id)
        .bind(&state.instance.generation).bind(version).bind(now + TTL_SECONDS)
        .execute(&mut *tx).await.map_err(ApiError::internal)?;
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "admin.password_reset_issued",
        "account",
        Some(&id),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok((
        [(header::CACHE_CONTROL, "no-store")],
        Json(json!({
            "account_id": id, "reset_code": code, "expires_at": now + TTL_SECONDS
        })),
    ))
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Reset {
    account_id: String,
    device_id: String,
    encryption_public_key: String,
    reset_code: String,
    new_kdf: auth::KdfParams,
    new_login_verifier: String,
    account_key_envelope: Value,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Completion {
    reset: Reset,
    signature: String,
}

#[derive(sqlx::FromRow, PartialEq)]
struct Authorization {
    issued_by: String,
    credential_version: i64,
    signing_public_key: String,
}

async fn authorize(
    conn: &mut sqlx::SqliteConnection,
    state: &AppState,
    reset: &Reset,
) -> Result<Authorization, ApiError> {
    sqlx::query_as(
        "SELECT r.issued_by,r.credential_version,d.signing_public_key
         FROM admin_password_resets r JOIN devices d ON d.user_id=r.user_id
         JOIN auth_credentials c ON c.user_id=r.user_id AND c.credential_version=r.credential_version
         JOIN users a ON a.user_id=r.issued_by AND a.status='active'
         JOIN users u ON u.user_id=r.user_id AND u.status='active'
         WHERE r.user_id=? AND r.code_hash=? AND r.expires_at>? AND r.generation=?
         AND d.device_id=? AND d.encryption_public_key=? AND d.status='active'",
    ).bind(&reset.account_id).bind(sha256_hex(reset.reset_code.as_bytes()))
        .bind(Utc::now().timestamp()).bind(&state.instance.generation)
        .bind(&reset.device_id).bind(&reset.encryption_public_key)
        .fetch_optional(conn).await.map_err(ApiError::internal)?.ok_or_else(ApiError::unauthorized)
}

async fn complete(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Result<Json<Completion>, JsonRejection>,
) -> Result<Json<Value>, ApiError> {
    if state.pg_sync_pool.is_some() {
        return Err(ApiError::not_found());
    }
    let Json(Completion { reset, signature }) = body.map_err(|_| invalid())?;
    let id = &reset.account_id;
    super::validate_admin_user_id(id)?;
    crate::recovery::take_rate_limit(
        &state,
        crate::rate_limit::AuthOperation::RecoveryComplete,
        id,
        peer,
    )
    .await?;
    if reset.reset_code.len() != 32 {
        return Err(ApiError::unauthorized());
    }
    // Check both factors before expensive Argon2 work. Re-read the grant and
    // public keys under the writer lock before consuming the authorization.
    let authz = {
        let mut conn = state.db.acquire().await.map_err(ApiError::internal)?;
        authorize(&mut conn, &state, &reset).await?
    };
    let payload = jcs(&json!({"protocol": CAPABILITY, "reset": reset}))?;
    auth::verify_key_signature(&authz.signing_public_key, &signature, &payload)
        .map_err(|_| ApiError::unauthorized())?;
    let password = prepare_password(
        &reset.new_kdf,
        &reset.new_login_verifier,
        &reset.account_key_envelope,
    )?;

    let mut tx = state
        .db
        .begin_with("BEGIN IMMEDIATE")
        .await
        .map_err(ApiError::internal)?;
    if authorize(&mut tx, &state, &reset).await? != authz {
        return Err(ApiError::unauthorized());
    }
    let role =
        instance_roles::check_capability(&mut tx, &state, &authz.issued_by, AccountsWrite).await?;
    eligible(&mut tx, &state, role, id).await?;

    require_device_keys(&mut tx, id, Some(&reset.device_id)).await?;
    replace_password(&mut tx, id, password, false).await?;
    audit::record_account_event_tx(
        &mut tx,
        &state,
        id,
        Some(&reset.device_id),
        "auth.password_reset",
        "account",
        Some(id),
        audit::AuditSource::Api,
        Utc::now().timestamp(),
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"status": "reset", "account_id": id})))
}

// A single active device must cover all Vault keys, including historical
// epochs, before the old password keyring can safely be retired. Direct
// resets check the whole device inventory without sending it to the admin.
async fn require_device_keys(
    tx: &mut Transaction<'_, Sqlite>,
    id: &str,
    device: Option<&str>,
) -> Result<(), ApiError> {
    let covered: bool = sqlx::query_scalar(
        "WITH required(vault_id, epoch) AS (
           SELECT vault_id,key_epoch FROM account_vault_key_wraps WHERE user_id=?1
           UNION SELECT vault_id,epoch FROM vault_key_envelopes WHERE recipient_user_id=?1
           UNION SELECT v.vault_id,v.active_epoch FROM vault_members m JOIN vaults v USING(vault_id)
                 WHERE m.user_id=?1 AND m.state='active' AND v.state IN ('active','deleting')
         )
         SELECT EXISTS(
           SELECT 1 FROM devices d WHERE d.user_id=?1 AND d.status='active'
             AND (?2 IS NULL OR d.device_id=?2)
             AND NOT EXISTS (
               SELECT vault_id,epoch FROM required
               EXCEPT SELECT vault_id,epoch FROM vault_key_envelopes
                 WHERE recipient_user_id=?1 AND recipient_device_id=d.device_id
             )
         )",
    )
    .bind(id)
    .bind(device)
    .fetch_one(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    if !covered {
        return Err(unsuitable_device());
    }
    Ok(())
}

async fn replace_password(
    tx: &mut Transaction<'_, Sqlite>,
    id: &str,
    password: PreparedPassword,
    direct: bool,
) -> Result<(), ApiError> {
    sqlx::query(
        "UPDATE auth_credentials SET login_verifier_hash=?,verifier_salt=?,kdf_json=?,
         account_key_envelope=?,admin_set_version=CASE WHEN ? THEN credential_version+1 END,
         credential_version=credential_version+1 WHERE user_id=?",
    )
    .bind(password.hash)
    .bind(password.salt)
    .bind(password.kdf)
    .bind(password.envelope)
    .bind(direct)
    .bind(id)
    .execute(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query("UPDATE sessions SET revoked_at=? WHERE user_id=? AND revoked_at IS NULL")
        .bind(now_rfc3339())
        .bind(id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    for sql in [
        "DELETE FROM admin_password_resets WHERE user_id=?1 OR issued_by=?1",
        "DELETE FROM auth_mfa_login_challenges WHERE user_id=?",
        "DELETE FROM cli_device_logins WHERE user_id=?",
        "DELETE FROM relay_tickets WHERE user_id=?",
        "DELETE FROM notification_tickets WHERE user_id=?",
        "DELETE FROM account_vault_key_wraps WHERE user_id=?",
    ] {
        sqlx::query(sql)
            .bind(id)
            .execute(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    }
    Ok(())
}
