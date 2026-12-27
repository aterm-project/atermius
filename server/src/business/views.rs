use super::*;
use sqlx::{Column, TypeInfo, ValueRef, sqlite::SqliteRow};

pub(super) fn json_row(row: &SqliteRow) -> Result<Value> {
    let mut record = json!({});
    for col in row.columns() {
        let i = col.ordinal();
        let value = row.try_get_raw(i).map_err(db)?;
        record[col.name()] = if value.is_null() {
            Value::Null
        } else {
            match value.type_info().name() {
                "INTEGER" | "BOOLEAN" => json!(row.try_get::<i64, _>(i).map_err(db)?),
                "REAL" => json!(row.try_get::<f64, _>(i).map_err(db)?),
                _ => json!(row.try_get::<String, _>(i).map_err(db)?),
            }
        };
    }
    Ok(record)
}
pub(super) async fn profile(
    tx: &mut Tx<'_>,
    uid: &str,
    base: i64,
    ceiling: usize,
) -> Result<Value> {
    let mut result=json_row(&sqlx::query("SELECT
 (SELECT COALESCE(SUM(amount),0) FROM biz_ledger WHERE user_id=?1 AND pocket='balance') AS balance,
 (SELECT COALESCE(SUM(amount),0) FROM biz_ledger WHERE user_id=?1 AND pocket='earnings') AS earnings,
 (SELECT COALESCE(SUM(amount),0) FROM biz_rewards WHERE user_id=?1 AND state='pending') AS frozen,
 (SELECT COUNT(*) FROM biz_referrals WHERE owner=?1) AS invited,
 (SELECT COUNT(*) FROM biz_tickets WHERE user_id=?1 AND state!='closed') AS tickets,
 (SELECT COUNT(*) FROM biz_orders WHERE user_id=?1 AND state IN ('pending','submitted')) AS unpaid,
 (SELECT title FROM biz_orders WHERE extra_nodes=0 AND user_id=?1 AND state='paid' AND starts<=unixepoch() AND ends>unixepoch() ORDER BY vaults DESC,ends DESC LIMIT 1) AS plan,
 (SELECT MAX(ends) FROM biz_orders WHERE user_id=?1 AND state='paid' AND COALESCE(family,plan)=
 (SELECT COALESCE(family,plan) FROM biz_orders WHERE extra_nodes=0 AND user_id=?1 AND state='paid' AND starts<=unixepoch() AND ends>unixepoch() ORDER BY vaults DESC,ends DESC LIMIT 1)) AS ends,
 (SELECT name FROM biz_groups g JOIN biz_profiles p ON g.id=p.group_id WHERE p.user_id=?1) AS team,
 (SELECT discount FROM biz_groups g JOIN biz_profiles p ON g.id=p.group_id WHERE p.user_id=?1) AS discount,
 (SELECT state FROM biz_advertisers WHERE user_id=?1) AS advertiser,
 (SELECT note FROM biz_advertisers WHERE user_id=?1) AS decision,
 (SELECT notice FROM online_settings WHERE id=1) AS notice").bind(uid).fetch_one(&mut **tx).await.map_err(db)?)?;
    result["limit"] = json!(vault_limit(tx, uid, base).await?);
    result["base"] = json!(base);
    result["connections"] = json!(catalog::connection_limit(tx, uid, ceiling).await?);
    result["connection_cap"] = json!(ceiling);
    let mut cfg = json_row(
        &sqlx::query("SELECT * FROM biz_settings")
            .fetch_one(&mut **tx)
            .await
            .map_err(db)?,
    )?;
    cfg["stripe"] = json!(super::payments::available());
    if result["advertiser"].is_string() {
        result["ad_terms"] = json!(advertising::terms(tx, uid).await?);
        result["ad_usage"] = json!(advertising::usage(tx, uid).await?);
    }
    result["settings"] = cfg;
    Ok(result)
}
#[derive(Deserialize, Default)]
#[serde(default, deny_unknown_fields)]
pub(super) struct Params {
    admin: bool,
    offset: u32,
    search: String,
    kind: String,
    thread: String,
}
pub(super) async fn list(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(page): Path<String>,
    Query(f): Query<Params>,
) -> Result<Json<Value>> {
    let actor = principal(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(db)?;
    if f.admin {
        if matches!(page.as_str(), "users" | "tickets" | "thread" | "groups") {
            instance_roles::require_instance_capability_read_tx(
                &mut tx,
                &state,
                &actor,
                instance_roles::InstanceCapability::AccountsRead,
            )
            .await?;
        } else {
            admin::require_instance_admin_read_tx(&mut tx, &state, &actor).await?
        }
    } else {
        crate::require_active_session_device_read_tx(&mut tx, &actor).await?;
    }
    if f.offset > 1_000_000 || f.search.len() > 320 || f.kind.len() > 40 || f.thread.len() > 64 {
        return Err(invalid("筛选条件过长"));
    }
    if matches!(
        page.as_str(),
        "nodes" | "resources" | "seats" | "tokens" | "checks" | "events"
    ) {
        if !access::enabled(&state) {
            return Err(ApiError::not_found());
        }
        return Ok(Json(
            nodes::listing(&state, &mut tx, &actor.user_id, &page, f.admin, f.offset).await?,
        ));
    }
    if page == "overview" && f.admin {
        return Ok(Json(summary(&mut tx).await?));
    }
    // All SQL fragments are internal constants. Bind the viewer and scope even
    // for pages with no search terms, and always paginate after authorization.
    let source=match page.as_str(){
 "users" if f.admin=>"SELECT u.user_id AS id,u.username,u.email,(SELECT tier FROM biz_access WHERE user_id=u.user_id) AS tier,u.status AS state,u.created_at AS registered,p.memo,p.group_id,g.name AS team,
 (SELECT COUNT(*) FROM devices WHERE user_id=u.user_id AND status='active') AS devices,
 (SELECT COUNT(*) FROM sessions WHERE user_id=u.user_id AND revoked_at IS NULL AND unixepoch(access_expires_at)>unixepoch()) AS sessions,
 (SELECT COALESCE(SUM(amount),0) FROM biz_ledger WHERE user_id=u.user_id AND pocket='balance') AS balance,
 (SELECT title FROM biz_orders WHERE extra_nodes=0 AND user_id=u.user_id AND state='paid' AND starts<=unixepoch() AND ends>unixepoch() ORDER BY vaults DESC,ends DESC LIMIT 1) AS plan,
 (SELECT MAX(ends) FROM biz_orders WHERE user_id=u.user_id AND state='paid' AND COALESCE(family,plan)=
 (SELECT COALESCE(family,plan) FROM biz_orders WHERE extra_nodes=0 AND user_id=u.user_id AND state='paid' AND starts<=unixepoch() AND ends>unixepoch() ORDER BY vaults DESC,ends DESC LIMIT 1)) AS ends
 FROM users u LEFT JOIN biz_profiles p ON u.user_id=p.user_id LEFT JOIN biz_groups g ON g.id=p.group_id ORDER BY u.created_at DESC",
 "groups" if f.admin=>"SELECT g.*,(SELECT COUNT(*) FROM biz_profiles p WHERE p.group_id=g.id) AS members FROM biz_groups g ORDER BY name",
 "plans"=>"SELECT * FROM biz_plans WHERE (?2 OR active=1) AND (?4='' OR (?4='pack' AND extra_nodes>0) OR (?4='tier' AND extra_nodes=0)) ORDER BY extra_nodes,price,id",
 "codes" if f.admin=>"SELECT id,kind,label,value,remaining,expires,active,created FROM biz_codes WHERE kind=?4 ORDER BY created DESC,id",
 "orders"=>"SELECT o.id,o.user_id,u.username,o.title,o.plan,o.kind,o.price,o.amount,o.channel,o.state,o.days,o.vaults,o.connections,o.tier,o.extra_nodes,o.family,o.currency,o.note,o.ref,o.created,o.paid,o.starts,o.ends,o.refunded
 FROM biz_orders o LEFT JOIN users u ON u.user_id=o.user_id WHERE (?2 OR o.user_id=?1) AND (?4='' OR o.kind=?4) ORDER BY o.created DESC,o.rowid DESC",
 "ledger"=>"SELECT l.*,u.username FROM biz_ledger l LEFT JOIN users u ON u.user_id=l.user_id WHERE (?2 OR l.user_id=?1) AND (?4='' OR l.kind=?4 OR l.pocket=?4) ORDER BY l.id DESC",
 "wallets" if f.admin=>"SELECT u.user_id AS id,u.username,COALESCE(SUM(l.amount) FILTER(WHERE pocket='balance'),0) AS balance,COALESCE(SUM(l.amount) FILTER(WHERE pocket='earnings'),0) AS earnings,COUNT(l.id) AS entries FROM users u LEFT JOIN biz_ledger l ON l.user_id=u.user_id GROUP BY u.user_id ORDER BY entries DESC,u.username",
 "withdrawals"=>"SELECT p.*,u.username FROM biz_payouts p LEFT JOIN users u ON u.user_id=p.user_id WHERE ?2 OR p.user_id=?1 ORDER BY p.created DESC,p.id",
 "rewards"=>"SELECT r.id,r.amount,r.source,r.kind,r.state,r.created,r.release_at,CASE WHEN ?2 OR r.kind='order' THEN r.ref END AS ref,u.username FROM biz_rewards r LEFT JOIN users u ON u.user_id=r.user_id WHERE (?2 OR r.user_id=?1) AND (?4='' OR r.kind=?4 OR r.source=?4) ORDER BY r.created DESC,r.id",
 "links"=>"SELECT l.id,l.owner,l.kind,l.title,l.channel,l.active,l.clicks,l.created,COALESCE(l.public_path,l.landing) AS landing,u.username,(SELECT COUNT(*) FROM biz_referrals WHERE link_id=l.id) AS registrations,
 (SELECT COUNT(*) FROM biz_referrals f JOIN biz_orders o ON f.user_id=o.user_id WHERE f.link_id=l.id AND o.state='paid' AND o.kind='plan') AS orders,
 (SELECT COALESCE(SUM(o.amount),0) FROM biz_referrals f JOIN biz_orders o ON f.user_id=o.user_id WHERE f.link_id=l.id AND o.state='paid' AND o.kind='plan') AS revenue
 FROM biz_links l JOIN users u ON u.user_id=l.owner WHERE (?2 OR l.owner=?1) AND (?4='' OR l.kind=?4) ORDER BY l.created DESC,l.id",
 "referrals" if f.admin=>"SELECT r.user_id AS id,u.username,o.username AS inviter,l.title,l.channel,r.kind,r.created FROM biz_referrals r JOIN users u ON u.user_id=r.user_id LEFT JOIN users o ON o.user_id=r.owner LEFT JOIN biz_links l ON l.id=r.link_id ORDER BY r.created DESC",
 "advertisers" if f.admin=>"SELECT a.*,a.user_id AS id,u.username FROM biz_advertisers a JOIN users u ON u.user_id=a.user_id ORDER BY a.created DESC",
 "posts"=>"SELECT * FROM biz_posts WHERE (?2 OR active=1) AND (?4='' OR kind=?4) ORDER BY created DESC,id",
 "tickets"=>"SELECT t.*,u.username,(SELECT COUNT(*) FROM biz_messages WHERE ticket=t.id) AS replies FROM biz_tickets t LEFT JOIN users u ON u.user_id=t.user_id WHERE ?2 OR t.user_id=?1 ORDER BY updated DESC,t.id",
 "thread"=>"SELECT m.* FROM biz_messages m JOIN biz_tickets t ON t.id=m.ticket WHERE (?2 OR t.user_id=?1) AND t.id=?5 ORDER BY m.id",
 "audit-log" if f.admin=>"SELECT a.*,u.username FROM biz_operations a LEFT JOIN users u ON u.user_id=a.actor ORDER BY a.created DESC,a.rowid DESC",
 "reports" if f.admin=>"SELECT date(created,'unixepoch') AS day,COUNT(*) AS orders,
 COALESCE(SUM(amount) FILTER(WHERE state='paid' AND kind='plan'),0) AS revenue,
 COALESCE(SUM(amount) FILTER(WHERE state='paid' AND kind='recharge'),0) AS recharge,
 COALESCE(SUM(amount) FILTER(WHERE state='refunded'),0) AS refunds,
 COUNT(*) FILTER(WHERE state='paid') AS paid_count FROM biz_orders GROUP BY day ORDER BY day DESC",
 _=>return Err(ApiError::not_found())
 };
    let cols = match page.as_str() {
        "users" => "username,email,team,plan,memo,state,id",
        "groups" | "plans" => "name,id",
        "codes" => "label,id",
        "orders" => "id,username,state,title,ref",
        "ledger" => "username,kind,ref,memo",
        "wallets" => "username",
        "withdrawals" | "rewards" => "username,id,state",
        "links" => "id,username,title,channel",
        "referrals" => "username,inviter,title,channel",
        "advertisers" => "username,name,state",
        "posts" => "title,body",
        "tickets" => "username,title,state",
        "thread" => "body",
        "audit-log" => "username,action,target",
        _ => "day",
    };
    let filters = cols
        .split(',')
        .map(|s| format!("instr(lower({s}),?3)>0"))
        .collect::<Vec<_>>()
        .join(" OR ");
    let query = format!(
        "SELECT * FROM ({source}) WHERE (?3='' OR {filters}) AND ?1 IS NOT NULL AND ?2 IS NOT NULL AND ?4 IS NOT NULL AND ?5 IS NOT NULL LIMIT 51 OFFSET ?6"
    );
    let rows = sqlx::query(&query)
        .bind(&actor.user_id)
        .bind(f.admin)
        .bind(f.search.trim().to_lowercase())
        .bind(f.kind)
        .bind(f.thread)
        .bind(i64::from(f.offset))
        .fetch_all(&mut *tx)
        .await
        .map_err(db)?;
    let items = rows
        .iter()
        .take(50)
        .map(json_row)
        .collect::<Result<Vec<_>>>()?;
    tx.commit().await.map_err(db)?;
    Ok(Json(
        json!({"items":items,"more":rows.len()>50,"currency":"USD"}),
    ))
}

async fn summary(tx: &mut Tx<'_>) -> Result<Value> {
    let mut result=json_row(&sqlx::query("SELECT (SELECT COUNT(*) FROM users WHERE status='active') AS users,
 (SELECT COUNT(DISTINCT user_id) FROM biz_orders WHERE state='paid' AND starts<=unixepoch() AND ends>unixepoch()) AS subscribers,
 (SELECT COALESCE(SUM(amount),0) FROM biz_orders WHERE kind='plan' AND state='paid') AS revenue,
 (SELECT COALESCE(SUM(amount),0) FROM biz_orders WHERE kind='recharge' AND state='paid') AS recharge,
 (SELECT COALESCE(SUM(amount),0) FROM biz_orders WHERE state='refunded') AS refunds,
 (SELECT COUNT(*) FROM biz_orders WHERE state='submitted') AS submitted,
 (SELECT COALESCE(SUM(amount),0) FROM biz_ledger WHERE pocket='balance') AS balance,
 (SELECT COALESCE(SUM(amount),0) FROM biz_rewards WHERE state='pending') AS frozen,
 (SELECT COUNT(*) FROM biz_tickets WHERE state='open') AS tickets,
 (SELECT COUNT(*) FROM biz_payouts WHERE state='pending') AS withdrawals,
 (SELECT COUNT(*) FROM biz_advertisers WHERE state='pending') AS advertisers,
 (SELECT COUNT(*) FROM biz_referrals) AS signups,
 (SELECT COALESCE(SUM(clicks),0) FROM biz_links) AS clicks,
 (SELECT COUNT(*) FROM biz_plans WHERE active=1) AS plans").fetch_one(&mut **tx).await.map_err(db)?)?;
    let rows=sqlx::query("WITH RECURSIVE days(day) AS (SELECT date('now','-13 days') UNION ALL SELECT date(day,'+1 day') FROM days WHERE day<date('now'))
 SELECT day,(SELECT COUNT(*) FROM users WHERE date(created_at)=day) AS users,
 (SELECT COUNT(*) FROM biz_referrals WHERE date(created,'unixepoch')=day) AS signups,
 (SELECT COALESCE(SUM(amount),0) FROM biz_orders WHERE kind='plan' AND state='paid' AND date(paid,'unixepoch')=day) AS revenue
 FROM days ORDER BY day").fetch_all(&mut **tx).await.map_err(db)?;
    result["currency"] = json!("USD");
    result["series"] = json!(rows.iter().map(json_row).collect::<Result<Vec<_>>>()?);
    Ok(result)
}
