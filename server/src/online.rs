//! Optional hosted account center. Member codes are never Vault, organization
//! or administrator invitations. Only the first response carries the secret.
use crate::{
    ApiError, AppState,
    account_names::AccountNames,
    admin, audit, auth,
    instance_roles::{self, InstanceCapability},
};
use axum::{
    Json, Router,
    extract::{Path, Query, State},
    http::{HeaderMap, StatusCode},
    routing::{get, post, put},
};
use chrono::Utc;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, Transaction};
use uuid::Uuid;

#[cfg(test)]
#[path = "online_tests.rs"]
mod tests;

// The dot disambiguates this token from all base64url operator credentials.
pub(crate) const PREFIX: &str = "at1.";
type Tx<'a> = Transaction<'a, Sqlite>;

pub(crate) fn routes(app: Router<AppState>) -> Router<AppState> {
    app.route("/api/v1/online", get(center))
        .route("/api/v1/online/invitations", post(issue))
        .route("/api/v1/online/invitations/{id}/revoke", post(revoke))
        .route("/api/v1/admin/online", get(dashboard))
        .route("/api/v1/admin/online/settings", put(update))
        .route(
            "/api/v1/admin/online/invitations/{id}/revoke",
            post(admin_revoke),
        )
}

#[derive(Deserialize, Serialize, sqlx::FromRow)]
#[serde(deny_unknown_fields)]
struct Settings {
    revision: i64,
    member_daily: i64,
    instance_daily: i64,
    lifetime_days: i64,
    notice: String,
}

async fn settings(tx: &mut Tx<'_>) -> Result<Settings, ApiError> {
    sqlx::query_as("SELECT * FROM online_settings WHERE id=1")
        .fetch_one(&mut **tx)
        .await
        .map_err(ApiError::internal)
}

async fn update(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(s): Json<Settings>,
) -> Result<Json<Value>, ApiError> {
    let user = crate::business::principal(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    admin::require_instance_admin_write_tx(&mut tx, &state, &user).await?;
    if !(0..=100).contains(&s.member_daily)
        || !(1..=10000).contains(&s.instance_daily)
        || !(1..=30).contains(&s.lifetime_days)
        || s.notice.chars().count() > 1000
        || s.notice
            .chars()
            .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
    {
        return Err(ApiError::bad_request(
            "INVALID_ONLINE_SETTINGS",
            "invalid invitation policy or notice",
        ));
    }
    let result = sqlx::query(
        "UPDATE online_settings SET revision=revision+1, member_daily=?, instance_daily=?,
                lifetime_days=?, notice=? WHERE id=1 AND revision=?",
    )
    .bind(s.member_daily)
    .bind(s.instance_daily)
    .bind(s.lifetime_days)
    .bind(s.notice.trim())
    .bind(s.revision)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if result.rows_affected() != 1 {
        return Err(ApiError::conflict(
            "ONLINE_SETTINGS_CHANGED",
            "refresh before editing this policy",
        ));
    }
    let now = Utc::now().timestamp();
    if s.member_daily == 0 {
        sqlx::query("UPDATE online_invitations SET revoked=?1 WHERE revoked IS NULL AND redeemed IS NULL AND expires>?1")
            .bind(now).execute(&mut *tx).await.map_err(ApiError::internal)?;
    }
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "instance.online_settings_updated",
        "online_settings",
        None,
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"revision":s.revision+1})))
}

// UTC day boundaries. Revoked and redeemed invitations still count.
async fn remaining(tx: &mut Tx<'_>, s: &Settings, id: &str, now: i64) -> Result<i64, ApiError> {
    if s.member_daily == 0 {
        return Ok(0);
    }
    let start = now - now.rem_euclid(86400);
    let (all, own): (i64, i64) = sqlx::query_as(
        "SELECT COUNT(*),COUNT(*) FILTER (WHERE issuer=?) FROM online_invitations WHERE created>=?",
    )
    .bind(id)
    .bind(start)
    .fetch_one(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    Ok((s.member_daily - own).min(s.instance_daily - all).max(0))
}

async fn issue(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    let user = crate::business::principal(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    // Serialize quota, policy and session checks with issuance.
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    let s = settings(&mut tx).await?;
    let now = Utc::now().timestamp();
    if remaining(&mut tx, &s, &user.user_id, now).await? == 0 {
        return Err(ApiError::forbidden(
            "ONLINE_INVITATION_LIMIT",
            "no invitation allowance left",
        ));
    }
    let expires = now + s.lifetime_days * 86400;
    let token = format!("{PREFIX}{}", auth::random_token());
    let id = Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO online_invitations(id,token_hash,issuer,created,expires) VALUES(?,?,?,?,?)",
    )
    .bind(&id)
    .bind(crate::sha256_hex(token.as_bytes()))
    .bind(&user.user_id)
    .bind(now)
    .bind(expires)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    audit::record_account_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        Some(&user.device_id),
        "account.online_invitation_issued",
        "online_invitation",
        Some(&id),
        audit::AuditSource::Api,
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok((
        StatusCode::CREATED,
        Json(json!({"id":id,"token":token,"expires":expires})),
    ))
}

async fn revoke(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    revoke_as(&state, headers, id, false).await
}
async fn admin_revoke(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    revoke_as(&state, headers, id, true).await
}
async fn revoke_as(
    state: &AppState,
    headers: HeaderMap,
    id: String,
    as_admin: bool,
) -> Result<Json<Value>, ApiError> {
    let user = crate::business::principal(state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    if as_admin {
        instance_roles::require_instance_capability_write_tx(
            &mut tx,
            state,
            &user,
            InstanceCapability::AccountsWrite,
        )
        .await?;
    } else {
        crate::require_active_session_device_tx(&mut tx, &user).await?;
    }
    let now = Utc::now().timestamp();
    let result = sqlx::query(
        "UPDATE online_invitations SET revoked=?1 WHERE id=?2 AND (?3 OR issuer=?4)
            AND redeemed IS NULL AND revoked IS NULL AND expires>?1",
    )
    .bind(now)
    .bind(&id)
    .bind(as_admin)
    .bind(&user.user_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if result.rows_affected() != 1 {
        return Err(ApiError::not_found());
    }
    if as_admin {
        audit::record_instance_admin_event_tx(
            &mut tx,
            state,
            &user.user_id,
            &user.device_id,
            "instance.online_invitation_revoked",
            "online_invitation",
            Some(&id),
            now,
        )
        .await?;
    } else {
        audit::record_account_event_tx(
            &mut tx,
            state,
            &user.user_id,
            Some(&user.device_id),
            "account.online_invitation_revoked",
            "online_invitation",
            Some(&id),
            audit::AuditSource::Api,
            now,
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"revoked":true})))
}

#[derive(Deserialize, Default)]
#[serde(default, deny_unknown_fields)]
struct Filters {
    offset: u32,
    status: String,
    search: String,
}
async fn center(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(filters): Query<Filters>,
) -> Result<Json<Value>, ApiError> {
    list(&state, headers, filters, false).await
}
async fn dashboard(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(filters): Query<Filters>,
) -> Result<Json<Value>, ApiError> {
    list(&state, headers, filters, true).await
}
async fn list(
    state: &AppState,
    headers: HeaderMap,
    f: Filters,
    as_admin: bool,
) -> Result<Json<Value>, ApiError> {
    let user = crate::business::principal(state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    if as_admin {
        instance_roles::require_instance_capability_read_tx(
            &mut tx,
            state,
            &user,
            InstanceCapability::AccountsRead,
        )
        .await?;
    } else {
        crate::require_active_session_device_read_tx(&mut tx, &user).await?;
    }
    if f.offset > 1_000_000
        || !matches!(
            f.status.as_str(),
            "" | "pending" | "redeemed" | "revoked" | "expired"
        )
        || f.search.len() > 320
        || (!as_admin && !f.search.is_empty())
    {
        return Err(ApiError::bad_request(
            "INVALID_ONLINE_FILTER",
            "invalid invitation filter",
        ));
    }
    let now = Utc::now().timestamp();
    let s = settings(&mut tx).await?;
    let mut value =
        json!({"notice":s.notice,"member_daily":s.member_daily,"lifetime_days":s.lifetime_days});
    if as_admin {
        let row = sqlx::query("SELECT (SELECT COUNT(*) FROM users WHERE status='active') AS active, \
            (SELECT COUNT(*) FROM users WHERE unixepoch(created_at)>=?1) AS new_accounts, \
            COUNT(*) FILTER (WHERE created>=?1) AS issued, COUNT(*) FILTER (WHERE redeemed>=?1) AS joined, \
            COUNT(*) FILTER (WHERE redeemed IS NULL AND revoked IS NULL AND expires>?2) AS pending FROM online_invitations")
            .bind(now-7*86400).bind(now).fetch_one(&mut *tx).await.map_err(ApiError::internal)?;
        value["settings"] = json!(s);
        for field in ["active", "new_accounts", "issued", "joined", "pending"] {
            value[field] = json!(row.get::<i64, _>(field));
        }
    } else {
        value["remaining"] = json!(remaining(&mut tx, &s, &user.user_id, now).await?);
    }
    // Keep member reads on the (issuer, created, id) index. Only the
    // administrative query needs the joins that expose account names.
    let source = if as_admin {
        "SELECT i.id, i.created, i.expires, i.redeemed, i.revoked,
                u.username AS sender, r.username AS recipient
           FROM online_invitations i JOIN users u ON u.user_id=i.issuer
           LEFT JOIN users r ON r.user_id=i.recipient
          WHERE ?1='' OR instr(u.username,?1)>0 OR instr(r.username,?1)>0"
    } else {
        "SELECT id, created, expires, redeemed, revoked FROM online_invitations WHERE issuer=?1"
    };
    let term = f.search.trim().to_lowercase();
    let statement = format!(
        "WITH scoped AS ({source}), history AS (
             SELECT scoped.*,
                    CASE WHEN redeemed IS NOT NULL THEN 'redeemed'
                         WHEN revoked IS NOT NULL THEN 'revoked'
                         WHEN expires<=?2 THEN 'expired' ELSE 'pending' END AS status
               FROM scoped
         )
         SELECT * FROM history WHERE ?3='' OR status=?3
         ORDER BY created DESC,id DESC LIMIT 21 OFFSET ?4"
    );
    let rows = sqlx::query(&statement)
        .bind(if as_admin { &term } else { &user.user_id })
        .bind(now)
        .bind(&f.status)
        .bind(i64::from(f.offset))
        .fetch_all(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    value["has_more"] = json!(rows.len() > 20);
    let mut items = Vec::new();
    for row in rows.iter().take(20) {
        let mut item = json!({"id":row.get::<String,_>("id"),"status":row.get::<String,_>("status"),
            "created":row.get::<i64,_>("created"),"expires":row.get::<i64,_>("expires"),
            "redeemed":row.get::<Option<i64>,_>("redeemed"),"revoked":row.get::<Option<i64>,_>("revoked")});
        if as_admin {
            item["issuer"] = json!(row.get::<String, _>("sender"));
            item["recipient"] = json!(row.get::<Option<String>, _>("recipient"));
        }
        items.push(item);
    }
    value["invitations"] = json!(items);
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(value))
}

// Called under the registration writer reservation, before expensive password
// work. Member codes cannot assert an unverified email, take an operator's
// reserved name, or claim any name on the instance administrator allowlist.
pub(crate) async fn validate_tx(
    tx: &mut Tx<'_>,
    state: &AppState,
    token: &str,
    names: &AccountNames,
) -> Result<String, ApiError> {
    if names.email.is_some() || names.include_root(state) {
        return Err(auth::account_invitation_invalid());
    }
    sqlx::query_scalar("SELECT i.id FROM online_invitations i JOIN users u ON u.user_id=i.issuer
        WHERE i.token_hash=?1 AND u.status='active' AND i.redeemed IS NULL AND i.revoked IS NULL AND i.expires>unixepoch()
        AND EXISTS(SELECT 1 FROM online_settings WHERE member_daily>0)
        AND NOT EXISTS(SELECT 1 FROM account_invitations WHERE (username=?2 OR email=?2)
        AND consumed_at IS NULL AND revoked_at IS NULL AND unixepoch(expires_at)>unixepoch())")
        .bind(crate::sha256_hex(token.as_bytes())).bind(&names.username)
        .fetch_optional(&mut **tx).await.map_err(ApiError::internal)?.ok_or_else(auth::account_invitation_invalid)
}

pub(crate) async fn redeem_tx(
    tx: &mut Tx<'_>,
    state: &AppState,
    id: &str,
    user_id: &str,
    device_id: &str,
) -> Result<(), ApiError> {
    let now = Utc::now().timestamp();
    let result = sqlx::query(
        "UPDATE online_invitations SET redeemed=?1,recipient=?2
          WHERE id=?3 AND redeemed IS NULL AND revoked IS NULL AND expires>?1",
    )
    .bind(now)
    .bind(user_id)
    .bind(id)
    .execute(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    if result.rows_affected() != 1 {
        return Err(auth::account_invitation_invalid());
    }
    audit::record_account_event_tx(
        tx,
        state,
        user_id,
        Some(device_id),
        "account.online_invitation_redeemed",
        "online_invitation",
        Some(id),
        audit::AuditSource::Api,
        now,
    )
    .await
}

pub(crate) async fn prune(
    state: &AppState,
    cutoff: i64,
    max_batches: usize,
) -> Result<(), ApiError> {
    for _ in 0..max_batches {
        let result = sqlx::query("DELETE FROM online_invitations WHERE id IN
            (SELECT id FROM online_invitations WHERE COALESCE(redeemed,revoked,expires)<? LIMIT 500)")
            .bind(cutoff).execute(&state.db).await.map_err(ApiError::internal)?;
        if result.rows_affected() < 500 {
            break;
        }
    }
    Ok(())
}
