use super::access::{self, BUSINESS, PRO};
use super::actions::{optional, text};
use super::*;

pub(super) fn member(op: &str) -> bool {
    matches!(
        op,
        "seat_invite"
            | "seat_accept"
            | "seat_remove"
            | "node_pause"
            | "node_resume"
            | "node_revoke"
            | "node_share"
            | "node_unshare"
            | "resource_request"
            | "resource_cancel"
    )
}

fn endpoint(raw: &str, web: bool) -> Result<&str> {
    let url = url::Url::parse(raw).map_err(|_| invalid("请输入完整地址"))?;
    let valid = if web {
        url.scheme() == "https"
    } else {
        url.scheme() == "ssh" && matches!(url.path(), "" | "/")
    };
    if !valid
        || !url.has_host()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(invalid("地址不能包含身份凭据、参数或片段"));
    }
    Ok(raw)
}
pub(super) async fn change(
    tx: &mut Tx<'_>,
    uid: &str,
    op: &str,
    key: &str,
    fresh: &str,
    v: &Value,
) -> Result<Option<(String, String)>> {
    let a = access::get(tx, uid).await?;
    let mut disconnect = None;
    match op {
        "seat_invite" => {
            a.require(BUSINESS)?;
            if a.payer != uid {
                return Err(invalid("仅订阅持有人可分配席位"));
            }
            let target = text(v, "username", 320)?.to_lowercase();
            let member: String = sqlx::query_scalar(
                "SELECT user_id FROM users WHERE username=? AND status='active' AND user_id!=?",
            )
            .bind(target)
            .bind(uid)
            .fetch_optional(&mut **tx)
            .await
            .map_err(db)?
            .ok_or_else(|| invalid("请填写其他有效账户的用户名"))?;
            if access::get(tx, &member).await?.tier == BUSINESS {
                return Err(conflict("该账户已有 Business 权益"));
            }
            let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM biz_seats WHERE sponsor=?")
                .bind(uid)
                .fetch_one(&mut **tx)
                .await
                .map_err(db)?;
            if n >= 2 {
                return Err(conflict("3 人席位已满，包含订阅持有人"));
            }
            sqlx::query("INSERT INTO biz_seats(member,sponsor,created) VALUES(?,?,unixepoch())")
                .bind(member)
                .bind(uid)
                .execute(&mut **tx)
                .await
                .map_err(|_| conflict("该账户已加入团队或已有待处理邀请"))?;
        }
        "seat_accept" => {
            let sponsor = access::get(tx, key).await?;
            sponsor.require(BUSINESS)?;
            if sponsor.payer != key || a.tier == BUSINESS {
                return Err(conflict("席位不可用"));
            }
            check(sqlx::query("UPDATE biz_seats SET accepted=unixepoch() WHERE sponsor=? AND member=? AND accepted IS NULL")
     .bind(key).bind(uid).execute(&mut **tx).await.map_err(db)?)?;
        }
        "seat_remove" => {
            let removed:String=sqlx::query_scalar("DELETE FROM biz_seats WHERE (member=?1 AND sponsor=?2) OR (member=?2 AND sponsor=?1) RETURNING member")
       .bind(uid).bind(key).fetch_optional(&mut **tx).await.map_err(db)?.ok_or_else(ApiError::not_found)?;
            sqlx::query("UPDATE biz_nodes SET shared_with=NULL,endpoint=NULL WHERE owner=?")
                .bind(removed)
                .execute(&mut **tx)
                .await
                .map_err(db)?;
        }
        "node_pause" | "node_resume" | "node_revoke" | "node_share" | "node_unshare"
        | "admin_node_pause" => {
            let owner: String = sqlx::query_scalar(
                "SELECT owner FROM biz_nodes WHERE device_id=? AND (owner=? OR ?)",
            )
            .bind(key)
            .bind(uid)
            .bind(op == "admin_node_pause")
            .fetch_optional(&mut **tx)
            .await
            .map_err(db)?
            .ok_or_else(ApiError::not_found)?;
            match op {
                "node_revoke" => {
                    sqlx::query("DELETE FROM biz_checks WHERE owner=? AND device_id=?")
                        .bind(uid)
                        .bind(key)
                        .execute(&mut **tx)
                        .await
                        .map_err(db)?;
                    // The CLI revocation trigger closes its session and revokes its device.
                    sqlx::query(
                        "DELETE FROM cli_device_logins WHERE user_id=? AND cli_device_id=?",
                    )
                    .bind(uid)
                    .bind(key)
                    .execute(&mut **tx)
                    .await
                    .map_err(db)?;
                    check(
                        sqlx::query("DELETE FROM biz_nodes WHERE owner=? AND device_id=?")
                            .bind(uid)
                            .bind(key)
                            .execute(&mut **tx)
                            .await
                            .map_err(db)?,
                    )?;
                    disconnect = Some((owner, key.to_owned()));
                }
                "node_share" => {
                    a.require(BUSINESS)?;
                    access::node_check(tx, uid, key).await?;
                    let address = endpoint(text(v, "endpoint", 512)?, false)?;
                    sqlx::query("UPDATE biz_nodes SET shared_with=?,endpoint=? WHERE device_id=?")
                        .bind(a.payer)
                        .bind(address)
                        .bind(key)
                        .execute(&mut **tx)
                        .await
                        .map_err(db)?;
                }
                "node_unshare" => {
                    sqlx::query(
                        "UPDATE biz_nodes SET shared_with=NULL,endpoint=NULL WHERE device_id=?",
                    )
                    .bind(key)
                    .execute(&mut **tx)
                    .await
                    .map_err(db)?;
                }
                "node_resume" => {
                    access::reserve(tx, uid, key).await?;
                    check(sqlx::query("UPDATE biz_nodes SET paused=0,registered=unixepoch() WHERE device_id=? AND paused=1")
        .bind(key).execute(&mut **tx).await.map_err(db)?)?;
                    access::node_check(tx, uid, key).await?;
                }
                _ => {
                    check(sqlx::query("UPDATE biz_nodes SET paused=1,shared_with=NULL,endpoint=NULL WHERE device_id=? AND paused=0").bind(key).execute(&mut **tx).await.map_err(db)?)?;
                    disconnect = Some((owner, key.to_owned()));
                }
            }
        }
        "resource_request" => {
            a.require(PRO)?;
            let kind = text(v, "kind", 20)?;
            if !matches!(kind, "vm" | "jump" | "automation" | "mcp") {
                return Err(invalid("请选择资源类型"));
            }
            check(sqlx::query("INSERT INTO biz_resources(id,user_id,kind,name,region,note,state,created,updated)
       SELECT ?7,?1,?2,?3,?4,?5,'requested',unixepoch(),unixepoch() WHERE
       (SELECT COUNT(*) FROM biz_resources WHERE user_id=?1 AND kind=?2 AND state IN ('active','requested'))<?6")
       .bind(uid).bind(kind).bind(text(v,"name",80)?).bind(text(v,"region",80)?).bind(optional(v,"note",240)?)
       .bind(if kind=="jump"{5}else{1}).bind(fresh).execute(&mut **tx).await.map_err(db)?)?;
        }
        "resource_cancel" => {
            check(sqlx::query("UPDATE biz_resources SET state='closed',updated=unixepoch() WHERE id=? AND user_id=? AND state='requested'").bind(key).bind(uid).execute(&mut **tx).await.map_err(db)?)?;
        }
        "resource_decide" => {
            let (target, kind, previous): (String, String, String) =
                sqlx::query_as("SELECT user_id,kind,state FROM biz_resources WHERE id=?")
                    .bind(key)
                    .fetch_optional(&mut **tx)
                    .await
                    .map_err(db)?
                    .ok_or_else(ApiError::not_found)?;
            let next = text(v, "state", 16)?;
            if !matches!(
                (previous.as_str(), next),
                ("requested", "active" | "rejected") | ("active", "closed")
            ) {
                return Err(conflict("请核对当前资源状态"));
            }
            let address = if next == "active" {
                access::get(tx, &target).await?.require(PRO)?;
                endpoint(
                    text(v, "endpoint", 512)?,
                    matches!(kind.as_str(), "mcp" | "automation"),
                )?
            } else {
                ""
            };
            check(sqlx::query("UPDATE biz_resources SET endpoint=?,state=?,note=?,updated=unixepoch() WHERE id=? AND state=?")
     .bind(address).bind(next).bind(optional(v,"note",240)?).bind(key).bind(previous).execute(&mut **tx).await.map_err(db)?)?;
        }
        _ => return Err(invalid("未知的节点操作")),
    }
    Ok(disconnect)
}

pub(super) async fn listing(
    state: &AppState,
    tx: &mut Tx<'_>,
    uid: &str,
    page: &str,
    as_admin: bool,
    offset: u32,
) -> Result<Value> {
    let access = access::get(tx, uid).await?;
    let rows=match page{
  "tokens" if !as_admin=>sqlx::query("SELECT t.id,t.owner,u.username,t.label,t.created,t.expires,t.last_used,t.team,
    CASE WHEN t.expires<=unixepoch() THEN 'expired' WHEN t.approved IS NULL THEN 'pending' ELSE 'active' END AS state
    FROM biz_agent_tokens t JOIN users u ON u.user_id=t.owner WHERE t.owner=?1 OR t.team=?1 ORDER BY t.created DESC,t.id LIMIT 51 OFFSET ?2")
    .bind(uid).bind(i64::from(offset)).fetch_all(&mut **tx).await.map_err(db)?,
  "checks" if !as_admin=>sqlx::query("SELECT c.id,c.device_id,d.name,c.minutes,c.last_run,c.last_state AS state,c.failures,c.next_at FROM biz_checks c JOIN devices d ON d.device_id=c.device_id WHERE c.owner=? ORDER BY next_at,c.id LIMIT 51 OFFSET ?")
    .bind(uid).bind(i64::from(offset)).fetch_all(&mut **tx).await.map_err(db)?,
  "events" if !as_admin=>sqlx::query("SELECT id,agent,action,result,created FROM biz_agent_events WHERE owner=? ORDER BY id DESC LIMIT 51 OFFSET ?")
    .bind(uid).bind(i64::from(offset)).fetch_all(&mut **tx).await.map_err(db)?,
  "nodes"=>sqlx::query("SELECT n.device_id AS id,n.owner,u.username,d.name,n.registered,
     n.paused,n.endpoint, r.last_online_at,json_extract(r.advert_json,'$.platform') AS platform,
     json_extract(r.advert_json,'$.app_version') AS version,
     CASE WHEN n.paused THEN 'paused' WHEN d.status!='active' OR b.position IS NULL THEN 'expired'
      WHEN b.position>b.slots THEN 'over' ELSE 'active' END AS state
     FROM biz_nodes n JOIN devices d ON d.device_id=n.device_id JOIN users u ON u.user_id=n.owner
     LEFT JOIN remote_access_devices r ON r.device_id=n.device_id
     LEFT JOIN biz_node_usage b ON n.device_id=b.device_id
     WHERE ?1 OR n.owner=?2 OR (n.shared_with=?3 AND b.payer=?3 AND b.position<=b.slots AND ?4=3)
     ORDER BY n.registered,n.device_id LIMIT 51 OFFSET ?5")
     .bind(as_admin).bind(uid).bind(&access.payer).bind(access.tier).bind(i64::from(offset)).fetch_all(&mut **tx).await.map_err(db)?,
  "seats"=>sqlx::query("SELECT CASE WHEN s.sponsor=?1 THEN s.member ELSE s.sponsor END AS id,s.sponsor,s.member,
     u.username AS member_name,o.username AS sponsor_name,s.created,s.accepted,
     CASE WHEN s.accepted IS NULL THEN 'invited' WHEN b.tier=3 AND b.payer=s.sponsor THEN 'active' ELSE 'expired' END AS state
     FROM biz_seats s JOIN users u ON u.user_id=s.member JOIN users o ON o.user_id=s.sponsor LEFT JOIN biz_access b ON b.user_id=s.member
     WHERE s.sponsor=?1 OR s.member=?1 OR ?2 ORDER BY s.created DESC,s.member LIMIT 51 OFFSET ?3")
     .bind(uid).bind(as_admin).bind(i64::from(offset)).fetch_all(&mut **tx).await.map_err(db)?,
  "resources"=>sqlx::query("SELECT r.id,r.user_id,u.username,r.name,r.kind,r.note,r.region,r.created,r.updated,
     CASE WHEN r.state='active' AND COALESCE(a.tier,0)<2 THEN 'expired' ELSE r.state END AS state,
     CASE WHEN ?1 OR (r.state='active' AND a.tier>=2) THEN r.endpoint ELSE '' END AS endpoint
     FROM biz_resources r JOIN users u ON u.user_id=r.user_id LEFT JOIN biz_access a ON a.user_id=r.user_id
     WHERE ?1 OR r.user_id=?2 ORDER BY r.updated DESC,r.id LIMIT 51 OFFSET ?3")
     .bind(as_admin).bind(uid).bind(i64::from(offset)).fetch_all(&mut **tx).await.map_err(db)?,
  _=>return Err(ApiError::not_found())
 };
    let mut items = Vec::new();
    for row in rows.iter().take(50) {
        let mut item = views::json_row(row)?;
        if page == "nodes" {
            let live = state.remote_access.live_devices(row.get("owner"));
            let device = live.get(row.get::<&str, _>("id"));
            item["online"] = json!(device.is_some_and(|d| d.online));
            item["accepting"] =
                json!(device.is_some_and(|d| d.accepting) && item["state"] == "active");
            if !as_admin && row.get::<&str, _>("owner") != uid {
                item["last_online_at"] = Value::Null;
                item["version"] = Value::Null;
            }
        }
        items.push(item);
    }
    Ok(json!({"items":items,"more":rows.len()>50}))
}
