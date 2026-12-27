//! Hosted commercial portal. Only the workspace can issue a portal session.
//! The portal credential cannot be used by Vault, SSH, device or sync APIs.
use crate::{ApiError, AppState, admin, auth, instance_roles};
use axum::{
    Json, Router,
    extract::{Path, Query, State},
    http::{HeaderMap, StatusCode, header},
    response::IntoResponse,
    routing::{get, post},
};
use chrono::Utc;
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, Transaction};
use uuid::Uuid;
pub(crate) mod access;
mod actions;
mod advertising;
mod agents;
mod catalog;
mod nodes;
mod orders;
mod payments;
#[cfg(test)]
mod tests;
mod views;

type Tx<'a> = Transaction<'a, Sqlite>;
type Result<T> = std::result::Result<T, ApiError>;
fn db(err: impl std::fmt::Display) -> ApiError {
    ApiError::internal(err)
}
fn invalid(message: &str) -> ApiError {
    ApiError::bad_request("BUSINESS_INVALID", message)
}
fn conflict(msg: &str) -> ApiError {
    ApiError::conflict("BUSINESS_CONFLICT", msg)
}
fn id() -> String {
    Uuid::new_v4().simple().to_string()
}
fn now() -> i64 {
    Utc::now().timestamp()
}
fn check(changed: sqlx::sqlite::SqliteQueryResult) -> Result<()> {
    if changed.rows_affected() != 1 {
        Err(conflict("记录已变更，请刷新后重试"))
    } else {
        Ok(())
    }
}

pub(crate) async fn start(state: AppState) -> Result<()> {
    if access::enabled(&state)
        || std::env::var("ATERMIUS_BUSINESS_CATALOG").as_deref() == Ok("usd-v1")
    {
        let mut tx = state.db.begin().await.map_err(db)?;
        catalog::initialize(&mut tx).await?;
        if access::enabled(&state) {
            access::install(&mut tx).await?;
        }
        tx.commit().await.map_err(db)?;
    }
    if access::enabled(&state) {
        agents::start(state.clone());
    }
    payments::start(state);
    Ok(())
}

pub(crate) async fn relay_limit(state: &AppState, user: &str) -> Result<usize> {
    let ceiling = state.config.relay_max_connections_per_user;
    if !state.online_enabled || state.pg_sync_only {
        return Ok(ceiling);
    }
    let mut tx = state.db.begin().await.map_err(db)?;
    let limit = if access::enabled(state) {
        let a = access::get(&mut tx, user).await?;
        if a.tier == 0 {
            0
        } else {
            ceiling.min(a.connections as usize)
        }
    } else {
        catalog::connection_limit(&mut tx, user, ceiling).await?
    };
    tx.commit().await.map_err(db)?;
    Ok(limit)
}
pub(crate) fn routes(router: Router<AppState>) -> Router<AppState> {
    router
        .route("/api/v1/business/session", post(connect).delete(disconnect))
        .route("/api/v1/business/me", get(me))
        .route("/api/v1/business/mcp", post(agents::mcp))
        .route("/api/v1/business/view/{page}", get(views::list))
        .route("/api/v1/business/act", post(actions::run))
        .route("/api/v1/business/checkout/{id}", post(payments::checkout))
        .route("/api/v1/business/sync/{id}", post(payments::sync))
        .route("/r/{code}", get(click))
}
fn cookie<'a>(headers: &'a HeaderMap, key: &str) -> Option<&'a str> {
    let mut values = headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|h| h.to_str().ok())
        .flat_map(|h| h.split(';'))
        .filter_map(|part| part.trim().split_once('='))
        .filter_map(|(name, v)| (name == key).then_some(v));
    let value = values.next()?;
    values.next().is_none().then_some(value)
}
const SESSION: &str = "__Host-atermius-business";
const SOURCE: &str = "__Host-atermius-source";
fn guard(state: &AppState, h: &HeaderMap) -> Result<()> {
    if !state.online_enabled
        || state.pg_sync_only
        || h.get("x-atermius-business").and_then(|x| x.to_str().ok()) != Some("1")
        || h.get(header::ORIGIN)
            .is_some_and(|v| v.to_str().ok() != state.config.public_origin.as_deref())
        || h.get("sec-fetch-site").is_some_and(|v| v != "same-origin")
    {
        return Err(ApiError::forbidden("BUSINESS_ORIGIN", "请从当前站点打开"));
    }
    Ok(())
}
async fn connect(State(state): State<AppState>, headers: HeaderMap) -> Result<impl IntoResponse> {
    let user = auth::authenticate(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(db)?;
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    let token = auth::random_token();
    sqlx::query("DELETE FROM biz_sessions WHERE expires<=? OR session_id=?")
        .bind(now())
        .bind(&user.session_id)
        .execute(&mut *tx)
        .await
        .map_err(db)?;
    sqlx::query("INSERT INTO biz_sessions(token_hash,session_id,expires) VALUES(?,?,?)")
        .bind(crate::sha256_hex(token.as_bytes()))
        .bind(&user.session_id)
        .bind(now() + 900)
        .execute(&mut *tx)
        .await
        .map_err(db)?;
    tx.commit().await.map_err(db)?;
    Ok((
        [(
            header::SET_COOKIE,
            format!("{SESSION}={token}; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=900"),
        )],
        Json(json!({"connected":true})),
    ))
}
async fn disconnect(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<impl IntoResponse> {
    guard(&state, &headers)?;
    if let Some(token) = cookie(&headers, SESSION) {
        sqlx::query("DELETE FROM biz_sessions WHERE token_hash=?")
            .bind(crate::sha256_hex(token.as_bytes()))
            .execute(&state.db)
            .await
            .map_err(db)?;
    }
    Ok((
        [(
            header::SET_COOKIE,
            format!("{SESSION}=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0"),
        )],
        Json(json!({"closed":true})),
    ))
}
pub(crate) async fn principal(state: &AppState, headers: &HeaderMap) -> Result<auth::AuthUser> {
    if headers.contains_key(header::AUTHORIZATION)
        || !state.online_enabled
        || state.pg_sync_only
        || !headers.contains_key("x-atermius-business")
    {
        return auth::authenticate(state, headers).await;
    }
    guard(state, headers)?;
    let token = cookie(headers, SESSION).ok_or_else(ApiError::unauthorized)?;
    let row=sqlx::query("SELECT s.user_id,s.device_id,s.session_id,s.access_hash FROM biz_sessions b
 JOIN sessions s ON s.session_id=b.session_id WHERE b.token_hash=? AND b.expires>? AND s.revoked_at IS NULL")
 .bind(crate::sha256_hex(token.as_bytes())).bind(now()).fetch_optional(&state.db).await.map_err(db)?.ok_or_else(ApiError::unauthorized)?;
    let user = auth::AuthUser {
        user_id: row.get(0),
        device_id: row.get(1),
        session_id: row.get(2),
        access_hash: row.get(3),
        declares_record_schema2: true,
        declares_sync_redaction_v1: true,
    };
    if headers
        .get("x-business-account")
        .and_then(|v| v.to_str().ok())
        != Some(&user.user_id)
    {
        return Err(ApiError::unauthorized());
    }
    Ok(user)
}
async fn me(State(state): State<AppState>, mut headers: HeaderMap) -> Result<Json<Value>> {
    if !headers.contains_key(header::AUTHORIZATION) {
        guard(&state, &headers)?;
        let token = cookie(&headers, SESSION).ok_or_else(ApiError::unauthorized)?;
        let actor:String=sqlx::query_scalar("SELECT s.user_id FROM biz_sessions b JOIN sessions s ON s.session_id=b.session_id WHERE b.token_hash=? AND b.expires>?")
 .bind(crate::sha256_hex(token.as_bytes())).bind(now()).fetch_optional(&state.db).await.map_err(db)?.ok_or_else(ApiError::unauthorized)?;
        headers.insert("x-business-account", actor.parse().map_err(db)?);
    }
    let user = principal(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(db)?;
    crate::require_active_session_device_read_tx(&mut tx, &user).await?;
    let name: String = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(&user.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(db)?;
    let role = instance_roles::check_capability(
        &mut tx,
        &state,
        &user.user_id,
        instance_roles::InstanceCapability::AccountsRead,
    )
    .await
    .ok()
    .map(|v| v.wire_name());
    let mut data = json!({"id":user.user_id,"name":name,"role":role});
    data["profile"] = views::profile(
        &mut tx,
        &user.user_id,
        state.vault_limits.max_vaults_per_user,
        state.config.relay_max_connections_per_user,
    )
    .await?;
    if access::enabled(&state) {
        let ent = access::profile(&state, &mut tx, &user.user_id).await?;
        data["profile"]["limit"] = ent["vaults"].clone();
        data["profile"]["connections"] = ent["connections"].clone();
        data["profile"]["subscription"] = ent;
    }
    tx.commit().await.map_err(db)?;
    Ok(Json(data))
}
async fn click(
    State(state): State<AppState>,
    Path(code): Path<String>,
) -> Result<impl IntoResponse> {
    if code.len() != 32 || !code.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(ApiError::not_found());
    }
    let landing: String = sqlx::query_scalar("UPDATE biz_links SET clicks=clicks+1 WHERE id=? AND active=1
        AND EXISTS(SELECT 1 FROM users WHERE user_id=owner AND status='active')
        AND (kind!='ad' OR EXISTS(SELECT 1 FROM biz_advertisers WHERE user_id=owner AND state='approved')) RETURNING COALESCE(public_path,landing)")
        .bind(&code).fetch_optional(&state.db).await.map_err(db)?.ok_or_else(ApiError::not_found)?;
    Ok((
        StatusCode::FOUND,
        [
            (header::LOCATION, landing),
            (header::CACHE_CONTROL, "no-store".to_owned()),
            (
                header::SET_COOKIE,
                format!("{SOURCE}={code}; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=2592000"),
            ),
        ],
    ))
}
pub(crate) async fn attribute(
    tx: &mut Tx<'_>,
    headers: &HeaderMap,
    user: &str,
    invite: Option<&str>,
) -> Result<()> {
    let source = cookie(headers, SOURCE).unwrap_or("");
    let link:Option<(String,String,String)>=sqlx::query_as("SELECT l.owner,l.kind,l.id FROM biz_links l JOIN users u ON u.user_id=l.owner WHERE l.id=? AND l.active=1 AND u.status='active' AND (l.kind!='ad' OR EXISTS(SELECT 1 FROM biz_advertisers a WHERE a.user_id=l.owner AND a.state='approved'))")
 .bind(source).fetch_optional(&mut **tx).await.map_err(db)?;
    let (owner, kind, code) = if let Some((owner, k, code)) = link {
        (owner, k, Some(code))
    } else if let Some(i) = invite {
        let issuer: String = sqlx::query_scalar("SELECT issuer FROM online_invitations WHERE id=?")
            .bind(i)
            .fetch_one(&mut **tx)
            .await
            .map_err(db)?;
        (issuer, "aff".to_owned(), None)
    } else {
        return Ok(());
    };
    if owner == user {
        return Ok(());
    }
    sqlx::query("INSERT INTO biz_referrals(user_id,owner,kind,link_id,created) VALUES(?,?,?,?,?)")
        .bind(user)
        .bind(&owner)
        .bind(&kind)
        .bind(code)
        .bind(now())
        .execute(&mut **tx)
        .await
        .map_err(db)?;
    if kind == "ad" {
        advertising::signup(tx, &owner, user).await?;
    }
    Ok(())
}
pub(crate) async fn vault_limit(tx: &mut Tx<'_>, user: &str, base: i64) -> Result<i64> {
    let paid:Option<i64>=sqlx::query_scalar("SELECT MAX(vaults) FROM biz_orders WHERE user_id=? AND state='paid' AND starts<=? AND ends>?")
 .bind(user).bind(now()).bind(now()).fetch_one(&mut **tx).await.map_err(db)?;
    Ok(base.max(paid.unwrap_or_default()))
}
