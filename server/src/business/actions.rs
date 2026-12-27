use super::*;
use orders::{balance, post_entry};

pub(super) fn optional<'a>(v: &'a Value, key: &str, max: usize) -> Result<&'a str> {
    let s = v[key].as_str().unwrap_or("").trim();
    if s.chars().count() > max || s.contains('\0') {
        return Err(invalid("字段过长或包含无效字符"));
    }
    Ok(s)
}
pub(super) fn text<'a>(v: &'a Value, key: &str, max: usize) -> Result<&'a str> {
    let s = optional(v, key, max)?;
    if s.is_empty() {
        return Err(invalid("请填写所有必填项"));
    }
    Ok(s)
}
pub(super) fn number(v: &Value, key: &str, low: i64, high: i64) -> Result<i64> {
    v[key]
        .as_i64()
        .filter(|n| (low..=high).contains(n))
        .ok_or_else(|| invalid(&format!("{key} 数值不在允许范围")))
}
pub(super) async fn active(tx: &mut Tx<'_>, uid: &str) -> Result<()> {
    if !sqlx::query_scalar::<_, bool>(
        "SELECT EXISTS(SELECT 1 FROM users WHERE user_id=? AND status='active')",
    )
    .bind(uid)
    .fetch_one(&mut **tx)
    .await
    .map_err(db)?
    {
        return Err(invalid("账户不存在或不可用"));
    }
    Ok(())
}
fn member(op: &str) -> bool {
    agents::command(op)
        || nodes::member(op)
        || matches!(
            op,
            "plan"
                | "recharge"
                | "cancel"
                | "submit"
                | "wallet"
                | "transfer"
                | "collect"
                | "withdraw"
                | "redeem"
                | "apply"
                | "new_link"
                | "toggle_link"
                | "ticket"
                | "reply"
                | "close"
        )
}

pub(super) async fn run(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(v): Json<Value>,
) -> Result<Json<Value>> {
    let actor = principal(&state, &headers).await?;
    let uid = actor.user_id.as_str();
    let op = text(&v, "action", 32)?;
    // A tab still displaying a legacy currency must not submit monetary actions.
    if v["currency"] != "USD" {
        return Err(invalid("当前仅接受 USD，请刷新页面再提交"));
    }
    let key = optional(&v, "id", 64)?;
    let request = Uuid::parse_str(text(&v, "request", 40)?)
        .map_err(|_| invalid("缺少操作编号"))?
        .to_string();
    let mut tx = state.db.begin().await.map_err(db)?;
    if member(op) {
        crate::require_active_session_device_tx(&mut tx, &actor).await?;
    } else if matches!(op, "staff_reply" | "staff_close" | "profile") {
        instance_roles::require_instance_capability_write_tx(
            &mut tx,
            &state,
            &actor,
            instance_roles::InstanceCapability::AccountsWrite,
        )
        .await?;
    } else {
        admin::require_instance_admin_write_tx(&mut tx, &state, &actor).await?;
    }
    if member(op) {
        let n: i64 =
            sqlx::query_scalar("SELECT COUNT(*) FROM biz_operations WHERE actor=? AND created>=?")
                .bind(uid)
                .bind(now() - 60)
                .fetch_one(&mut *tx)
                .await
                .map_err(db)?;
        if n >= 30 {
            return Err(ApiError::rate_limited(60));
        }
    }
    let start = sqlx::query(
        "INSERT OR IGNORE INTO biz_operations(id,actor,action,target,created) VALUES(?,?,?,?,?)",
    )
    .bind(&request)
    .bind(uid)
    .bind(op)
    .bind(key)
    .bind(now())
    .execute(&mut *tx)
    .await
    .map_err(db)?;
    if start.rows_affected() != 1 {
        return Err(conflict("该请求已经处理，请刷新查看结果"));
    }
    let mut disconnect = None;
    let mut result = json!({"ok":true});
    let fresh = id();
    let entity = if key.is_empty() { fresh.as_str() } else { key };
    let note = optional(&v, "note", 240)?;
    let enabled = v["active"].as_bool().unwrap_or(false);
    match op {
        op if agents::command(op) => {
            if !access::enabled(&state) {
                return Err(ApiError::not_found());
            }
            result = agents::change(&mut tx, uid, op, key, &fresh, &v).await?;
        }
        op if nodes::member(op) || matches!(op, "admin_node_pause" | "resource_decide") => {
            if !access::enabled(&state) {
                return Err(ApiError::not_found());
            }
            disconnect = nodes::change(&mut tx, uid, op, key, &fresh, &v).await?;
        }
        "plan" | "recharge" | "grant" => result = orders::create(&mut tx, uid, op, &v).await?,
        "cancel" | "admin_cancel" => {
            orders::cancel(&mut tx, key, (op == "cancel").then_some(uid), false).await?
        }
        "submit" => {
            let reference = text(&v, "ref", 140)?;
            check(sqlx::query("UPDATE biz_orders SET channel='manual',ref=?,state='submitted' WHERE id=? AND user_id=? AND state='pending' AND channel='' AND EXISTS (SELECT 1 FROM biz_settings WHERE channel!='' AND instructions!='')")
    .bind(reference).bind(key).bind(uid).execute(&mut *tx).await.map_err(db)?)?;
        }
        "confirm" => orders::settle(&mut tx, key, "manual", text(&v, "ref", 140)?).await?,
        "wallet" => {
            if !sqlx::query_scalar::<_, bool>(
                "SELECT EXISTS(SELECT 1 FROM biz_orders WHERE id=? AND user_id=?)",
            )
            .bind(key)
            .bind(uid)
            .fetch_one(&mut *tx)
            .await
            .map_err(db)?
            {
                return Err(ApiError::not_found());
            }
            orders::settle(&mut tx, key, "wallet", "").await?;
        }
        "refund" => orders::refund(&mut tx, key, text(&v, "note", 240)?, false).await?,
        "plan_save" => {
            let name = text(&v, "name", 60)?;
            let price = number(&v, "price", 1, 100_000_000)?;
            let days = number(&v, "days", 1, 3650)?;
            let tier = if access::enabled(&state) {
                number(&v, "tier", 0, 3)?
            } else {
                0
            };
            let packs = if access::enabled(&state) && tier == 0 {
                number(&v, "extra_nodes", 1, 200)?
            } else {
                0
            };
            let vaults = if packs > 0 {
                1
            } else {
                number(&v, "vaults", state.vault_limits.max_vaults_per_user, 4096)?
            };
            if !key.is_empty() && access::enabled(&state) {
                let prev: Option<(i64, i64)> =
                    sqlx::query_as("SELECT tier,extra_nodes FROM biz_plans WHERE id=?")
                        .bind(key)
                        .fetch_optional(&mut *tx)
                        .await
                        .map_err(db)?;
                if prev != Some((tier, packs)) {
                    return Err(invalid("商品的权益类型不可变更，请创建新商品"));
                }
            }
            let connections = if packs > 0 {
                Some(0)
            } else if v.get("connections").is_some() || access::enabled(&state) {
                Some(number(
                    &v,
                    "connections",
                    1,
                    state.config.relay_max_connections_per_user as i64,
                )?)
            } else {
                None
            };
            sqlx::query("INSERT INTO biz_plans(id,name,description,price,days,vaults,active,created,connections,tier,extra_nodes) VALUES(?,?,?,?,?,?,?,?,COALESCE(?9,0),?10,?11)
     ON CONFLICT(id) DO UPDATE SET name=excluded.name,description=excluded.description,price=excluded.price,days=excluded.days,vaults=excluded.vaults,active=excluded.active,connections=COALESCE(?9,biz_plans.connections)")
    .bind(entity).bind(name).bind(optional(&v,"description",600)?).bind(price).bind(days).bind(vaults).bind(enabled).bind(now()).bind(connections).bind(tier).bind(packs)
    .execute(&mut *tx).await.map_err(|_|conflict("套餐名称已使用"))?;
        }
        "settings" => {
            let channel = optional(&v, "channel", 60)?;
            let instructions = optional(&v, "instructions", 1000)?;
            if channel.is_empty() != instructions.is_empty() {
                return Err(invalid("请同时填写收款渠道和收款说明"));
            }
            check(sqlx::query("UPDATE biz_settings SET aff_bps=?,ad_bps=?,signup=?,minimum=?,hold_days=?,channel=?,instructions=?,transfer_enabled=?,withdrawal_enabled=?,revision=revision+1 WHERE revision=?")
     .bind(number(&v,"aff_bps",0,10000)?).bind(number(&v,"ad_bps",0,10000)?)
     .bind(number(&v,"signup",0,1_000_000)?).bind(number(&v,"minimum",1,100_000_000)?)
     .bind(number(&v,"hold_days",0,365)?).bind(channel).bind(instructions)
     .bind(v["transfer_enabled"].as_bool().unwrap_or(false)).bind(v["withdrawal_enabled"].as_bool().unwrap_or(false))
     .bind(number(&v,"revision",1,i64::MAX)?).execute(&mut *tx).await.map_err(db)?)?;
        }
        "group" => {
            sqlx::query("INSERT INTO biz_groups(id,name,discount) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,discount=excluded.discount")
    .bind(entity).bind(text(&v,"name",60)?).bind(number(&v,"discount",0,9900)?)
    .execute(&mut *tx).await.map_err(|_|conflict("分组名称已使用"))?;
        }
        "profile" => {
            let group = optional(&v, "group_id", 64)?;
            active(&mut tx, key).await?;
            sqlx::query("INSERT INTO biz_profiles(user_id,group_id,memo) VALUES(?,NULLIF(?,''),?) ON CONFLICT(user_id) DO UPDATE SET group_id=excluded.group_id,memo=excluded.memo")
    .bind(key).bind(group).bind(note).execute(&mut *tx).await.map_err(db)?;
        }
        "adjust" => {
            active(&mut tx, key).await?;
            post_entry(
                &mut tx,
                key,
                "balance",
                number(&v, "amount", -100_000_000, 100_000_000)?,
                "adjust",
                &request,
                text(&v, "note", 240)?,
            )
            .await?;
        }
        "code" => {
            let kind = text(&v, "kind", 12)?;
            if !matches!(kind, "coupon" | "gift") {
                return Err(invalid("类型无效"));
            }
            let code = if kind == "gift" {
                // The redeemable value must be independent of public and audit IDs.
                id().to_uppercase()
            } else {
                text(&v, "code", 48)?.to_ascii_uppercase()
            };
            let label = if kind == "gift" {
                format!("••••{}", &code[26..])
            } else {
                code.clone()
            };
            let count = if kind == "gift" {
                1
            } else {
                number(&v, "count", 1, 100000)?
            };
            sqlx::query("INSERT INTO biz_codes(id,kind,digest,label,value,remaining,expires,active,created) VALUES(?,?,?,?,?,?,?,1,?)")
     .bind(&fresh).bind(kind).bind(crate::sha256_hex(code.as_bytes())).bind(label).bind(number(&v,"value",1,100_000_000)?)
     .bind(count).bind(now()+number(&v,"days",1,3650)?*86400).bind(now()).execute(&mut *tx).await.map_err(|_|conflict("兑换码已存在"))?;
            result["code"] = json!(code);
        }
        "toggle_code" => check(
            sqlx::query("UPDATE biz_codes SET active=? WHERE id=?")
                .bind(enabled)
                .bind(key)
                .execute(&mut *tx)
                .await
                .map_err(db)?,
        )?,
        "redeem" => {
            let row:Option<(String,i64)>=sqlx::query_as("UPDATE biz_codes SET remaining=0 WHERE digest=? AND kind='gift' AND active=1 AND expires>? AND remaining=1 RETURNING id,value")
     .bind(crate::sha256_hex(text(&v,"code",96)?.to_ascii_uppercase().as_bytes())).bind(now()).fetch_optional(&mut *tx).await.map_err(db)?;
            let (code, value) = row.ok_or_else(|| invalid("礼品卡无效、已过期或已使用"))?;
            post_entry(&mut tx, uid, "balance", value, "gift", &code, "礼品卡").await?;
        }
        "transfer" | "collect" | "withdraw" => {
            let amount = number(&v, "amount", 1, 100_000_000)?;
            let cfg = sqlx::query("SELECT * FROM biz_settings")
                .fetch_one(&mut *tx)
                .await
                .map_err(db)?;
            if op == "transfer" {
                if !cfg.get::<bool, _>("transfer_enabled") {
                    return Err(invalid("站内转账未开启"));
                }
                let name = text(&v, "recipient", 320)?.to_lowercase();
                let dest: String = sqlx::query_scalar(
                    "SELECT user_id FROM users WHERE username=? AND status='active' AND user_id!=?",
                )
                .bind(&name)
                .bind(uid)
                .fetch_optional(&mut *tx)
                .await
                .map_err(db)?
                .ok_or_else(|| invalid("收款用户名无效"))?;
                post_entry(
                    &mut tx,
                    uid,
                    "balance",
                    -amount,
                    "transfer_out",
                    &request,
                    &name,
                )
                .await?;
                post_entry(
                    &mut tx,
                    &dest,
                    "balance",
                    amount,
                    "transfer_in",
                    &request,
                    "账户转入",
                )
                .await?;
            } else if op == "collect" {
                post_entry(
                    &mut tx,
                    uid,
                    "earnings",
                    -amount,
                    "collect",
                    &request,
                    "转入余额",
                )
                .await?;
                post_entry(
                    &mut tx,
                    uid,
                    "balance",
                    amount,
                    "collect",
                    &request,
                    "收益转入",
                )
                .await?;
            } else {
                if !cfg.get::<bool, _>("withdrawal_enabled")
                    || amount < cfg.get::<i64, _>("minimum")
                {
                    return Err(invalid("未开启提现或金额不足最低限额"));
                }
                post_entry(
                    &mut tx,
                    uid,
                    "earnings",
                    -amount,
                    "withdraw",
                    &fresh,
                    "提现申请",
                )
                .await?;
                sqlx::query("INSERT INTO biz_payouts(id,user_id,amount,destination,state,created) VALUES(?,?,?,?,'pending',?)")
      .bind(&fresh).bind(uid).bind(amount).bind(text(&v,"destination",200)?).bind(now()).execute(&mut *tx).await.map_err(db)?;
            }
        }
        "payout" => {
            let sent = v["approve"] == true;
            let (payee,amount):(String,i64)=sqlx::query_as("UPDATE biz_payouts SET state=?,note=? WHERE id=? AND state='pending' RETURNING user_id,amount")
     .bind(if sent{"sent"}else{"rejected"}).bind(text(&v,"note",240)?).bind(key).fetch_optional(&mut *tx).await.map_err(db)?.ok_or_else(||conflict("提现申请已处理"))?;
            if sent {
                active(&mut tx, &payee).await?;
                if balance(&mut tx, &payee, "earnings").await? < 0 {
                    return Err(conflict("存在待冲销佣金，请先驳回提现"));
                }
            } else {
                post_entry(
                    &mut tx,
                    &payee,
                    "earnings",
                    amount,
                    "returned",
                    key,
                    "提现退回",
                )
                .await?;
            }
        }
        "reward" => {
            if v["approve"] == true {
                let (payee,amount):(String,i64)=sqlx::query_as("UPDATE biz_rewards SET state='released' WHERE id=? AND state='pending' AND release_at<=? RETURNING user_id,amount")
        .bind(key).bind(now()).fetch_optional(&mut *tx).await.map_err(db)?.ok_or_else(||conflict("尚在观察期内或记录已处理"))?;
                active(&mut tx, &payee).await?;
                post_entry(
                    &mut tx,
                    &payee,
                    "earnings",
                    amount,
                    "commission",
                    key,
                    "推广收益",
                )
                .await?;
            } else {
                check(
                    sqlx::query(
                        "UPDATE biz_rewards SET state='rejected' WHERE id=? AND state='pending'",
                    )
                    .bind(key)
                    .execute(&mut *tx)
                    .await
                    .map_err(db)?,
                )?;
            }
        }
        "terms" => {
            let updated = if v["defaults"] == true {
                None
            } else {
                let plan: advertising::Terms = serde_json::from_value(v["terms"].clone())
                    .map_err(|_| invalid("请检查广告合作计划"))?;
                plan.validate()?;
                Some(serde_json::to_string(&plan).map_err(db)?)
            };
            check(
                sqlx::query("UPDATE biz_advertisers SET terms=? WHERE user_id=?")
                    .bind(updated)
                    .bind(key)
                    .execute(&mut *tx)
                    .await
                    .map_err(db)?,
            )?;
        }
        "landing" => {
            let (app,public)=landing(&state,text(&v,"landing",128)?).await?;
            check(sqlx::query("UPDATE biz_links SET landing=?,public_path=? WHERE id=?")
                .bind(app).bind(public).bind(key).execute(&mut *tx).await.map_err(db)?)?;
        }
        "apply" => {
            check(sqlx::query("INSERT INTO biz_advertisers(user_id,name,contact,description,state,note,created) VALUES(?,?,?,?,'pending','',?)
     ON CONFLICT(user_id) DO UPDATE SET state='pending',name=excluded.name,contact=excluded.contact,description=excluded.description,note='',created=excluded.created WHERE biz_advertisers.state='rejected'")
     .bind(uid).bind(text(&v,"name",80)?).bind(text(&v,"contact",160)?).bind(text(&v,"description",600)?).bind(now()).execute(&mut *tx).await.map_err(db)?)?;
        }
        "decide" => {
            let status = text(&v, "state", 20)?;
            if !matches!(status, "approved" | "rejected" | "suspended") {
                return Err(invalid("状态无效"));
            }
            check(
                sqlx::query(
                    "UPDATE biz_advertisers SET state=?,note=? WHERE user_id=? AND state=?",
                )
                .bind(status)
                .bind(note)
                .bind(key)
                .bind(text(&v, "previous", 20)?)
                .execute(&mut *tx)
                .await
                .map_err(db)?,
            )?;
        }
        "new_link" | "source" => {
            let kind = text(&v, "kind", 10)?;
            let owner = if op == "source" && kind == "aff" {
                text(&v, "user", 64)?
            } else {
                uid
            };
            if op == "source" {
                if !matches!(kind, "aff" | "source") {
                    return Err(invalid("请选择推广渠道"));
                }
                active(&mut tx, owner).await?;
            } else if kind == "ad" {
                if !sqlx::query_scalar::<_,bool>("SELECT EXISTS(SELECT 1 FROM biz_advertisers WHERE user_id=? AND state='approved')").bind(uid).fetch_one(&mut *tx).await.map_err(db)?{return Err(ApiError::forbidden("AD_APPROVAL","需要先通过广告商审核"))}
            } else if kind != "aff" {
                return Err(invalid("推广类型无效"));
            }
            let (app,public)=landing(&state,v["landing"].as_str().unwrap_or("/")).await?;
            check(sqlx::query("INSERT INTO biz_links(id,owner,kind,title,channel,active,created,landing,public_path) SELECT ?1,?2,?3,?4,?5,1,?6,?7,?8 WHERE (SELECT COUNT(*) FROM biz_links WHERE owner=?2)<200")
     .bind(&fresh).bind(owner).bind(kind).bind(text(&v,"title",80)?).bind(text(&v,"channel",60)?).bind(now()).bind(app).bind(public).execute(&mut *tx).await.map_err(db)?)?;
            result["url"] = json!(format!("/r/{fresh}"));
        }
        "toggle_link" | "admin_link" => {
            check(sqlx::query("UPDATE biz_links SET active=? WHERE id=? AND (? OR owner=?) AND (? OR active!=2)")
      .bind(if op=="admin_link" && !enabled {2}else{enabled as i32}).bind(key).bind(op=="admin_link").bind(uid).bind(op=="admin_link").execute(&mut *tx).await.map_err(db)?)?;
        }
        "publish" => {
            let kind = text(&v, "kind", 16)?;
            let url = optional(&v, "url", 1500)?;
            if !url.is_empty()
                && !url::Url::parse(url).is_ok_and(|u| {
                    u.scheme() == "https"
                        && u.has_host()
                        && u.username().is_empty()
                        && u.password().is_none()
                })
            {
                return Err(invalid("请输入 HTTPS 链接"));
            }
            sqlx::query("INSERT INTO biz_posts(id,kind,title,body,url,active,created) VALUES(?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,title=excluded.title,body=excluded.body,url=excluded.url,active=excluded.active")
     .bind(entity).bind(kind).bind(text(&v,"title",120)?).bind(text(&v,"body",5000)?).bind(url).bind(enabled).bind(now()).execute(&mut *tx).await.map_err(db)?;
        }
        "ticket" => {
            check(sqlx::query("INSERT INTO biz_tickets(id,user_id,title,state,created,updated) SELECT ?1,?2,?3,'open',?4,?4 WHERE (SELECT COUNT(*) FROM biz_tickets WHERE user_id=?2 AND state!='closed')<20")
    .bind(&fresh).bind(uid).bind(text(&v,"title",120)?).bind(now()).execute(&mut *tx).await.map_err(db)?)?;
            message(&mut tx, &fresh, false, &v).await?;
        }
        "reply" | "staff_reply" | "close" | "staff_close" => {
            let staff = op.starts_with("staff");
            let state = if op.ends_with("close") {
                "closed"
            } else if staff {
                "answered"
            } else {
                "open"
            };
            check(sqlx::query("UPDATE biz_tickets SET state=?,updated=? WHERE id=? AND state!='closed' AND (user_id=? OR ?)")
      .bind(state).bind(now()).bind(key).bind(uid).bind(staff).execute(&mut *tx).await.map_err(db)?)?;
            if state != "closed" {
                message(&mut tx, key, staff, &v).await?
            }
        }
        _ => return Err(invalid("不支持此操作")),
    }
    if key.is_empty() {
        sqlx::query("UPDATE biz_operations SET target=? WHERE id=?")
            .bind(result["id"].as_str().unwrap_or(&fresh))
            .bind(&request)
            .execute(&mut *tx)
            .await
            .map_err(db)?;
    }
    tx.commit().await.map_err(db)?;
    if let Some((owner, device)) = disconnect {
        state.remote_access.device_revoked(&owner, &device);
    }
    Ok(Json(result))
}

async fn message(tx: &mut Tx<'_>, key: &str, staff: bool, v: &Value) -> Result<()> {
    sqlx::query("INSERT INTO biz_messages(ticket,staff,body,created) VALUES(?,?,?,?)")
        .bind(key)
        .bind(staff)
        .bind(text(v, "body", 4000)?)
        .bind(now())
        .execute(&mut **tx)
        .await
        .map_err(db)?;
    Ok(())
}

async fn landing<'a>(state:&AppState,target:&'a str)->Result<(&'a str,Option<&'a str>)>{
    if matches!(target,"/"|"/user"|"/user/store"|"/user/content"){return Ok((target,None))}
    if target.starts_with("/cloud/") && target.ends_with('/') && target.len()<=128 &&
       !target.contains("//") && target.bytes().all(|c| c.is_ascii_lowercase()||c.is_ascii_digit()||c==b'/'||c==b'-')
       && let Some(web)=&state.config.web_dir
       && tokio::fs::try_exists(web.join(&target[1..]).join("index.html")).await.unwrap_or(false) {
         return Ok(("/",Some(target)))
    }
    Err(invalid("不支持该落地页"))
}
