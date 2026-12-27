use super::actions::{active, number, optional, text};
use super::*;

pub(super) async fn balance(tx: &mut Tx<'_>, user: &str, pocket: &str) -> Result<i64> {
    sqlx::query_scalar(
        "SELECT COALESCE(SUM(amount),0) FROM biz_ledger WHERE user_id=? AND pocket=?",
    )
    .bind(user)
    .bind(pocket)
    .fetch_one(&mut **tx)
    .await
    .map_err(db)
}
pub(super) async fn post_entry(
    tx: &mut Tx<'_>,
    user: &str,
    pocket: &str,
    amount: i64,
    kind: &str,
    reference: &str,
    note: &str,
) -> Result<()> {
    if amount == 0 {
        return Err(invalid("金额不能为零"));
    }
    if amount < 0 && kind != "clawback" && balance(tx, user, pocket).await? < -amount {
        return Err(conflict("可用金额不足"));
    }
    sqlx::query(
        "INSERT INTO biz_ledger(user_id,pocket,amount,kind,ref,memo,created) VALUES(?,?,?,?,?,?,?)",
    )
    .bind(user)
    .bind(pocket)
    .bind(amount)
    .bind(kind)
    .bind(reference)
    .bind(note)
    .bind(now())
    .execute(&mut **tx)
    .await
    .map_err(db)?;
    Ok(())
}
pub(super) async fn create(tx: &mut Tx<'_>, actor: &str, op: &str, v: &Value) -> Result<Value> {
    let uid = if op == "grant" {
        text(v, "user", 64)?
    } else {
        actor
    };
    active(tx, uid).await?;
    let key = id();
    let mut coupon = None;
    let mut family: Option<String> = None;
    let mut connections: i64 = 0;
    let mut tier = 0i64;
    let mut packs = 0i64;
    let (title, plan, price, mut amount, days, vaults) = if op == "recharge" {
        if !payments::available()
            && !sqlx::query_scalar::<_, bool>(
                "SELECT channel!='' AND instructions!='' FROM biz_settings",
            )
            .fetch_one(&mut **tx)
            .await
            .map_err(db)?
        {
            return Err(invalid("暂未开放充值渠道"));
        }
        let sum = number(v, "amount", 1, 100_000_000)?;
        ("余额充值".to_string(), None, sum, sum, 0, 0)
    } else {
        let p = text(v, "plan", 64)?;
        let row = sqlx::query("SELECT * FROM biz_plans WHERE id=? AND active=1")
            .bind(p)
            .fetch_optional(&mut **tx)
            .await
            .map_err(db)?
            .ok_or_else(ApiError::not_found)?;
        family = row.get("family");
        tier = row.get("tier");
        packs = row.get("extra_nodes");
        if packs > 0 {
            let access = access::get(tx, uid).await?;
            access.require(access::BASIC)?;
            if access.payer != uid {
                return Err(invalid("请由 Business 订阅持有人加购节点"));
            }
        }
        connections = row.get("connections");
        let price: i64 = row.get("price");
        let rebate:Option<i64>=sqlx::query_scalar("SELECT discount FROM biz_groups g JOIN biz_profiles p ON g.id=p.group_id WHERE p.user_id=?").bind(uid).fetch_optional(&mut **tx).await.map_err(db)?;
        let mut due = price - price * rebate.unwrap_or(0) / 10000;
        let code = optional(v, "code", 96)?;
        if op == "plan" && !code.is_empty() {
            let voucher:Option<(String,i64)>=sqlx::query_as("UPDATE biz_codes SET remaining=remaining-1 WHERE kind='coupon' AND digest=? AND active=1 AND remaining>0 AND expires>? RETURNING id,value")
    .bind(crate::sha256_hex(code.to_ascii_uppercase().as_bytes())).bind(now()).fetch_optional(&mut **tx).await.map_err(db)?;
            let (cid, discount) = voucher.ok_or_else(|| invalid("优惠码已过期、停用或用尽"))?;
            let used:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM biz_orders WHERE user_id=? AND code_id=? AND state!='cancelled')").bind(uid).bind(&cid).fetch_one(&mut **tx).await.map_err(db)?;
            if used {
                return Err(conflict("每个账户限用一次"));
            }
            coupon = Some(cid);
            due = (due - discount).max(0);
        }
        (
            row.get("name"),
            Some(p),
            price,
            due,
            row.get("days"),
            row.get("vaults"),
        )
    };
    if op == "grant" {
        amount = 0
    }
    let count: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM biz_orders WHERE user_id=? AND state IN ('pending','submitted')",
    )
    .bind(uid)
    .fetch_one(&mut **tx)
    .await
    .map_err(db)?;
    if count >= 20 && op != "grant" {
        return Err(conflict("请先处理待支付的订单"));
    }
    let referral:Option<(String,String,i64,i64)>=sqlx::query_as("SELECT r.owner,r.kind,CASE r.kind WHEN 'ad' THEN s.ad_bps ELSE s.aff_bps END,s.hold_days
  FROM biz_referrals r JOIN users u ON u.user_id=r.owner JOIN biz_settings s
  WHERE r.user_id=? AND u.status='active' AND r.kind!='source' AND (r.kind!='ad' OR EXISTS (SELECT 1 FROM biz_advertisers WHERE user_id=r.owner AND state='approved'))")
  .bind(uid).fetch_optional(&mut **tx).await.map_err(db)?;
    let (owner, source, mut rate, mut hold) = referral.unwrap_or_default();
    let mut repeat = None;
    let mut until = None;
    if source == "ad" {
        let plan = advertising::terms(tx, &owner).await?;
        rate = plan.first;
        repeat = Some(plan.repeat);
        hold = plan.hold_days;
        if plan.term_days > 0 {
            let joined: i64 =
                sqlx::query_scalar("SELECT created FROM biz_referrals WHERE user_id=?")
                    .bind(uid)
                    .fetch_one(&mut **tx)
                    .await
                    .map_err(db)?;
            until = Some(joined + plan.term_days * 86400);
        }
    }
    sqlx::query("INSERT INTO biz_orders(id,user_id,kind,plan,title,price,amount,days,vaults,code_id,state,created,affiliate,source,fee_bps,hold_days,note,repeat_bps,commission_until,family,connections,tier,extra_nodes)
 VALUES(?,?,?,?,?,?,?,?,?,?,'pending',?,NULLIF(?,''),NULLIF(?,''),?,?,?,?,?,?,?,?,?)")
 .bind(&key).bind(uid).bind(op).bind(plan).bind(&title).bind(price).bind(amount).bind(days).bind(vaults).bind(coupon)
 .bind(now()).bind(owner).bind(source).bind(rate).bind(hold).bind(optional(v,"note",240)?).bind(repeat).bind(until).bind(family).bind(connections).bind(tier).bind(packs).execute(&mut **tx).await.map_err(db)?;
    if amount == 0 {
        settle(tx, &key, if op == "grant" { "grant" } else { "coupon" }, "").await?;
    }
    Ok(json!({"id":key,"amount":amount}))
}
pub(super) async fn settle(
    tx: &mut Tx<'_>,
    key: &str,
    channel: &str,
    reference: &str,
) -> Result<()> {
    let row =
        sqlx::query("SELECT * FROM biz_orders WHERE id=? AND state IN ('pending','submitted')")
            .bind(key)
            .fetch_optional(&mut **tx)
            .await
            .map_err(db)?
            .ok_or_else(|| conflict("订单已处理"))?;
    let uid: &str = row.get("user_id");
    let kind: &str = row.get("kind");
    let amount: i64 = row.get("amount");
    let reserved: &str = row.get("channel");
    if (reserved == "stripe") != (channel == "stripe")
        || (!reserved.is_empty() && reserved != channel)
    {
        return Err(conflict("该订单已选择其他支付渠道"));
    }
    active(tx, uid).await?;
    if channel == "manual" {
        let duplicate:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM biz_orders WHERE channel='manual' AND ref=? AND state IN ('paid','refunded'))").bind(reference).fetch_one(&mut **tx).await.map_err(db)?;
        if duplicate || reference.is_empty() {
            return Err(conflict("请提供未使用的实收流水号"));
        }
    }
    if channel == "wallet" {
        if kind != "plan" || row.get::<&str, _>("state") != "pending" {
            return Err(conflict("只能用余额支付待付款的套餐订单"));
        }
        post_entry(
            tx,
            uid,
            "balance",
            -amount,
            "purchase",
            key,
            row.get("title"),
        )
        .await?;
    }
    let instant = now();
    let (start, end) = if kind == "recharge" {
        post_entry(tx, uid, "balance", amount, "recharge", key, "充值到账").await?;
        (None, None)
    } else if row.get::<i64, _>("extra_nodes") > 0 {
        let access = access::get(tx, uid).await?;
        access.require(access::BASIC)?;
        if access.payer != uid {
            return Err(invalid("团队席位不能单独购买节点包"));
        }
        (
            Some(instant),
            Some(instant + row.get::<i64, _>("days") * 86400),
        )
    } else {
        let last: Option<i64> = sqlx::query_scalar(
            "SELECT MAX(ends) FROM biz_orders WHERE user_id=? AND COALESCE(family,plan)=? AND state='paid'",
        )
        .bind(uid)
        .bind(row.get::<Option<&str>,_>("family").unwrap_or_else(||row.get("plan")))
        .fetch_one(&mut **tx)
        .await
        .map_err(db)?;
        let from = instant.max(last.unwrap_or_default());
        (Some(from), Some(from + row.get::<i64, _>("days") * 86400))
    };
    check(sqlx::query("UPDATE biz_orders SET state='paid',channel=?,ref=?,paid=?,starts=?,ends=? WHERE id=? AND state IN ('pending','submitted')")
  .bind(channel).bind(reference).bind(instant).bind(start).bind(end).bind(key).execute(&mut **tx).await.map_err(db)?)?;
    let mut rate = row.get::<i64, _>("fee_bps");
    if row.get::<Option<&str>, _>("source") == Some("ad") {
        let enabled: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM biz_advertisers WHERE user_id=? AND state='approved')",
        )
        .bind(row.get::<Option<&str>, _>("affiliate"))
        .fetch_one(&mut **tx)
        .await
        .map_err(db)?;
        if !enabled || row.get::<Option<i64>,_>("commission_until").is_some_and(|until|instant>=until){
            rate=0;
        }else if sqlx::query_scalar::<_,bool>("SELECT EXISTS(SELECT 1 FROM biz_orders WHERE user_id=? AND kind='plan' AND extra_nodes=0 AND amount>0 AND paid IS NOT NULL AND id!=?)")
            .bind(uid).bind(key).fetch_one(&mut **tx).await.map_err(db)?{
            rate=row.get::<Option<i64>,_>("repeat_bps").unwrap_or(rate);
        }
    }
    let reward = amount * rate / 10000;
    if kind == "plan" && reward > 0 && row.get::<i64, _>("extra_nodes") == 0 {
        sqlx::query("INSERT INTO biz_rewards(id,user_id,source,kind,ref,amount,release_at,state,created) VALUES(?,?,?,'order',?,?,?,'pending',?)")
   .bind(id()).bind(row.get::<&str,_>("affiliate")).bind(row.get::<&str,_>("source")).bind(key)
   .bind(reward).bind(instant+row.get::<i64,_>("hold_days")*86400).bind(instant).execute(&mut **tx).await.map_err(db)?;
    }
    Ok(())
}
pub(super) async fn refund(tx: &mut Tx<'_>, key: &str, note: &str, stripe: bool) -> Result<()> {
    let row = sqlx::query("SELECT * FROM biz_orders WHERE id=? AND state='paid'")
        .bind(key)
        .fetch_optional(&mut **tx)
        .await
        .map_err(db)?
        .ok_or_else(|| conflict("该订单不可退款"))?;
    let uid: &str = row.get("user_id");
    let channel: &str = row.get("channel");
    if (channel == "stripe") != stripe {
        return Err(conflict("请先在 Stripe 完成全额退款并同步"));
    }
    let amount: i64 = row.get("amount");
    if row.get::<&str, _>("kind") == "recharge" {
        post_entry(
            tx,
            uid,
            "balance",
            -amount,
            if stripe {
                "clawback"
            } else {
                "recharge_refund"
            },
            key,
            note,
        )
        .await?;
    } else if channel == "wallet" {
        post_entry(tx, uid, "balance", amount, "refund", key, note).await?;
    }
    let reward:Option<(String,String,i64,bool)>=sqlx::query_as("UPDATE biz_rewards SET state='reversed' WHERE ref=? AND kind='order' AND state IN ('pending','released')
 RETURNING id,user_id,amount,(SELECT COUNT(*) FROM biz_ledger WHERE ref=biz_rewards.id AND kind='commission')>0")
 .bind(key).fetch_optional(&mut **tx).await.map_err(db)?;
    if let Some((rid, owner, amount, credited)) = reward
        && credited
    {
        post_entry(
            tx,
            &owner,
            "earnings",
            -amount,
            "clawback",
            &rid,
            "退款冲销",
        )
        .await?;
    }
    check(
        sqlx::query(
            "UPDATE biz_orders SET state='refunded',refunded=?,note=? WHERE id=? AND state='paid'",
        )
        .bind(now())
        .bind(note)
        .bind(key)
        .execute(&mut **tx)
        .await
        .map_err(db)?,
    )?;
    // Preserve the remaining duration on later renewals, without a gap.
    if row.get::<i64, _>("extra_nodes") == 0
        && let Some(end) = row.get::<Option<i64>, _>("ends")
        && end > now()
    {
        let shift = end - now().max(row.get::<i64, _>("starts"));
        sqlx::query("UPDATE biz_orders SET starts=starts-?1,ends=ends-?1 WHERE user_id=?2 AND COALESCE(family,plan)=?3 AND state='paid' AND starts>=?4")
   .bind(shift).bind(uid).bind(row.get::<Option<&str>,_>("family").unwrap_or_else(||row.get("plan"))).bind(end).execute(&mut **tx).await.map_err(db)?;
    }
    Ok(())
}
pub(super) async fn cancel(
    tx: &mut Tx<'_>,
    key: &str,
    owner: Option<&str>,
    stripe: bool,
) -> Result<()> {
    let code: Option<Option<String>> = sqlx::query_scalar(
        "UPDATE biz_orders SET state='cancelled' WHERE id=?1 AND (?2 IS NULL OR user_id=?2)
 AND state IN ('pending','submitted') AND ((channel='stripe')=?3 OR ref='') RETURNING code_id",
    )
    .bind(key)
    .bind(owner)
    .bind(stripe)
    .fetch_optional(&mut **tx)
    .await
    .map_err(db)?;
    if let Some(code) = code.ok_or_else(|| conflict("请核对订单状态或同步支付渠道"))?
    {
        sqlx::query("UPDATE biz_codes SET remaining=remaining+1 WHERE id=?")
            .bind(code)
            .execute(&mut **tx)
            .await
            .map_err(db)?;
    }
    Ok(())
}
