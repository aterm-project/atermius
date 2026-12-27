//! Entitlements apply only to the opted-in hosted instance. A subscription
//! never grants access to a Vault, target device or another user's secrets.
use super::*;
use axum::{
    extract::{MatchedPath, Request},
    middleware::Next,
    response::Response,
};

pub(crate) const BASIC: i64 = 1;
pub(crate) const PRO: i64 = 2;
pub(crate) const BUSINESS: i64 = 3;
pub(crate) fn enabled(s: &AppState) -> bool {
    s.online_enabled && !s.pg_sync_only && s.subscriptions
}

#[derive(sqlx::FromRow)]
pub(crate) struct Access {
    pub tier: i64,
    pub slots: i64,
    pub payer: String,
    pub vaults: i64,
    pub connections: i64,
}
impl Access {
    pub fn require(&self, required: i64) -> Result<()> {
        if self.tier >= required {
            return Ok(());
        }
        Err(match required {
            BUSINESS => ApiError::forbidden("BUSINESS_REQUIRED", "Business membership required"),
            PRO => ApiError::forbidden("PRO_REQUIRED", "Pro or Business membership required"),
            _ => ApiError::forbidden("BASIC_REQUIRED", "Basic or higher membership required"),
        })
    }
}
pub(crate) async fn get(conn: &mut sqlx::SqliteConnection, uid: &str) -> Result<Access> {
    sqlx::query_as("SELECT tier,slots,payer,vaults,connections FROM biz_access WHERE user_id=?")
        .bind(uid)
        .fetch_optional(conn)
        .await
        .map_err(db)?
        .ok_or_else(ApiError::unauthorized)
}
pub(crate) async fn require(state: &AppState, uid: &str, tier: i64) -> Result<()> {
    if enabled(state) {
        let mut conn = state.db.acquire().await.map_err(db)?;
        get(&mut conn, uid).await?.require(tier)?;
    }
    Ok(())
}
pub(crate) async fn install(tx: &mut Tx<'_>) -> Result<()> {
    let updated =
        sqlx::query("UPDATE biz_settings SET node_catalog=1 WHERE id=1 AND node_catalog=0")
            .execute(&mut **tx)
            .await
            .map_err(db)?;
    if updated.rows_affected() == 0 {
        return Ok(());
    }
    // Keep the stable family identifiers so existing terms still renew and
    // refund in place. Rename the lower price before assigning the Pro label.
    for (family, old, label, tier, description) in [
        (
            "pro",
            "Pro",
            "Basic",
            BASIC,
            "跨设备互联，通过自己的在线设备访问远端主机。",
        ),
        (
            "team",
            "Team",
            "Pro",
            PRO,
            "云端 SSH 保持在线，可从其他设备接回会话。",
        ),
        (
            "business",
            "Business",
            "Business",
            BUSINESS,
            "含 3 人席位，团队共享节点额度、协作终端和权限管理。",
        ),
    ] {
        for days in [30, 365] {
            let code = format!("usd-{family}-{days}");
            sqlx::query("UPDATE biz_plans SET tier=?, name=CASE WHEN name=? THEN ? ELSE name END,description=? WHERE id=? AND family=?")
     .bind(tier).bind(format!("{old} · {days} 天")).bind(format!("{label} · {days} 天"))
     .bind(description).bind(&code).bind(family).execute(&mut **tx).await.map_err(db)?;
            sqlx::query("UPDATE biz_orders SET tier=? WHERE plan=? AND family=?")
                .bind(tier)
                .bind(&code)
                .bind(family)
                .execute(&mut **tx)
                .await
                .map_err(db)?;
        }
    }
    // A site-specific paid offer created before this release retains its
    // former services. Only the six standard products change their packaging.
    sqlx::query("UPDATE biz_plans SET tier=3 WHERE tier=0")
        .execute(&mut **tx)
        .await
        .map_err(db)?;
    sqlx::query("UPDATE biz_orders SET tier=3 WHERE tier=0 AND kind!='recharge'")
        .execute(&mut **tx)
        .await
        .map_err(db)?;
    for (nodes, price) in [(1, 100), (5, 400), (10, 700)] {
        sqlx::query("INSERT INTO biz_plans(id,name,description,price,days,vaults,active,created,connections,extra_nodes)
    VALUES(?,?,?, ?,30,1,1,unixepoch(),0,?)")
   .bind(format!("headless-{nodes}")).bind(format!("扩展 {nodes} 台 Headless 节点"))
   .bind("限有效付费账户加购，独立计时 30 天，可叠加。").bind(price).bind(nodes)
   .execute(&mut **tx).await.map_err(db)?;
    }
    Ok(())
}

pub(crate) async fn profile(state: &AppState, tx: &mut Tx<'_>, uid: &str) -> Result<Value> {
    let a = get(tx, uid).await?;
    let used: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM biz_node_usage WHERE payer=?")
        .bind(&a.payer)
        .fetch_one(&mut **tx)
        .await
        .map_err(db)?;
    let seat = a.payer != uid;
    let days:Option<i64>=sqlx::query_scalar("SELECT MAX(ends) FROM biz_orders WHERE user_id=? AND tier=? AND state='paid' AND extra_nodes=0 AND ends>unixepoch()").bind(&a.payer).bind(a.tier).fetch_one(&mut **tx).await.map_err(db)?;
    let seats: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM biz_seats WHERE sponsor=?")
        .bind(&a.payer)
        .fetch_one(&mut **tx)
        .await
        .map_err(db)?;
    Ok(
        json!({"tier":a.tier,"name":(["Free","Basic","Pro","Business"][a.tier as usize]),
 "headless":a.tier>=BASIC,"remote":a.tier>=BASIC,"cloud":a.tier>=PRO,"team":a.tier==BUSINESS,
 "nodes":a.slots,"used":used,"seat":seat,"seats":if a.tier==BUSINESS{3}else{1},"assigned":seats,
 "until":days,"vaults":a.vaults.max(state.vault_limits.max_vaults_per_user),
 "connections":if a.tier==0{0}else{a.connections.min(state.config.relay_max_connections_per_user as i64)}}),
    )
}

fn quota() -> ApiError {
    ApiError::conflict(
        "HEADLESS_NODE_LIMIT",
        "Headless node limit reached. Pause a node or add capacity.",
    )
}
pub(crate) async fn node_check(
    conn: &mut sqlx::SqliteConnection,
    uid: &str,
    device: &str,
) -> Result<()> {
    let ac = get(conn, uid).await?;
    ac.require(BASIC)?;
    let rank: Option<i64> =
        sqlx::query_scalar("SELECT position FROM biz_node_usage WHERE device_id=? AND owner=?")
            .bind(device)
            .bind(uid)
            .fetch_optional(&mut *conn)
            .await
            .map_err(db)?;
    if !rank.is_some_and(|n| n <= ac.slots) {
        return Err(quota());
    }
    Ok(())
}
pub(super) async fn reserve(tx: &mut Tx<'_>, uid: &str, device: &str) -> Result<()> {
    let account = get(tx, uid).await?;
    account.require(BASIC)?;
    let others: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM biz_node_usage WHERE payer=? AND device_id!=?")
            .bind(&account.payer)
            .bind(device)
            .fetch_one(&mut **tx)
            .await
            .map_err(db)?;
    if others >= account.slots {
        return Err(quota());
    }
    Ok(())
}
async fn is_cli(conn: &mut sqlx::SqliteConnection, uid: &str, device: &str) -> Result<bool> {
    sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM cli_device_logins WHERE cli_device_id=? AND user_id=?)",
    )
    .bind(device)
    .bind(uid)
    .fetch_one(conn)
    .await
    .map_err(db)
}
// Called after taking the SQLite writer lock and verifying the signed
// advert. A failed reservation rolls back with the rest of the advert.
pub(crate) async fn advertise(tx: &mut Tx<'_>, uid: &str, device: &str, on: bool) -> Result<()> {
    if !is_cli(tx, uid, device).await? {
        return Ok(());
    }
    if !on {
        sqlx::query("DELETE FROM biz_nodes WHERE owner=? AND device_id=? AND paused=0")
            .bind(uid)
            .bind(device)
            .execute(&mut **tx)
            .await
            .map_err(db)?;
        return Ok(());
    }
    let existing: bool =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM biz_nodes WHERE device_id=?)")
            .bind(device)
            .fetch_one(&mut **tx)
            .await
            .map_err(db)?;
    if !existing {
        reserve(tx, uid, device).await?;
    }
    sqlx::query("INSERT INTO biz_nodes(device_id,owner,registered) VALUES(?,?,unixepoch()) ON CONFLICT(device_id) DO NOTHING")
  .bind(device).bind(uid).execute(&mut **tx).await.map_err(db)?;
    node_check(tx, uid, device).await
}
pub(crate) async fn target(state: &AppState, uid: &str, device: &str) -> Result<()> {
    if !enabled(state) {
        return Ok(());
    }
    let mut tx = state.db.begin().await.map_err(db)?;
    if is_cli(&mut tx, uid, device).await? {
        node_check(&mut tx, uid, device).await?;
    }
    tx.commit().await.map_err(db)
}

fn needed(method: &str, path: &str) -> Option<i64> {
    if method == "DELETE" {
        return None;
    }
    let write = method == "POST" || method == "PUT";
    if path.starts_with("/api/v1/remote/")
        || path == "/api/v1/relay/tickets"
        || (write && path.ends_with("/uploads/init"))
    {
        return Some(BASIC);
    }
    if path.starts_with("/api/v1/orgs") && write {
        return Some(BUSINESS);
    }
    if path == "/api/v1/org-invitations/accept" && write {
        return Some(BUSINESS);
    }
    if !path.starts_with("/api/v1/vaults/{vault_id}/") {
        return None;
    }
    if path.contains("/cloud-ssh") {
        if path.ends_with("/joinable") || path.ends_with("/join-requests") {
            return Some(BUSINESS);
        }
        return write.then_some(PRO);
    }
    if path.contains("/terminal-sessions")
        || path.contains("/terminal-offers")
        || path.contains("/host-activity")
    {
        return Some(BUSINESS);
    }
    if write
        && (path.ends_with("/invitations")
            || path.ends_with("/maintenance")
            || path.ends_with("/organization")
            || path.contains("/grants/")
            || path.ends_with("/key-deliveries")
            || path.ends_with("/gateway-capsule")
            || path.ends_with("/share-links")
            || (path.contains("/share-links/") && method == "PUT"))
    {
        return Some(BUSINESS);
    }
    None
}
pub(crate) async fn gate(
    State(state): State<AppState>,
    req: Request,
    next: Next,
) -> Result<Response> {
    if let Some(path) = req.extensions().get::<MatchedPath>()
        && let Some(tier) = needed(req.method().as_str(), path.as_str())
    {
        let user = auth::authenticate(&state, req.headers()).await?;
        require(&state, &user.user_id, tier).await?;
    }
    Ok(next.run(req).await)
}
