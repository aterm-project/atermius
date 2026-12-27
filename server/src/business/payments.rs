//! Only Stripe's authenticated Checkout Session response can settle an order.
//! A return URL or a payment reference supplied by a browser is never proof.
use super::*;
use std::{path::PathBuf, time::Duration};
const BASE: &str = "https://api.stripe.com/v1/checkout/sessions";
fn key() -> Option<String> {
    let p = PathBuf::from(std::env::var_os("ATERMIUS_STRIPE_KEY_FILE")?);
    let s = std::fs::read_to_string(p).ok()?;
    let k = s.trim();
    (k.starts_with("sk_") || k.starts_with("rk_")).then(|| k.to_owned())
}
pub(super) fn available() -> bool {
    key().is_some()
}
fn provider_error() -> ApiError {
    ApiError::new(
        StatusCode::BAD_GATEWAY,
        "CHECKOUT_UNAVAILABLE",
        "无法核实 Stripe 订单，请稍后重试",
    )
}
fn client() -> Result<reqwest::Client> {
    reqwest::Client::builder()
        .timeout(Duration::from_secs(15))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(db)
}
async fn response(req: reqwest::RequestBuilder) -> Result<Value> {
    let k = key().ok_or_else(|| invalid("未配置 Stripe 收款密钥"))?;
    req.bearer_auth(k)
        .send()
        .await
        .map_err(|_| provider_error())?
        .error_for_status()
        .map_err(|_| provider_error())?
        .json()
        .await
        .map_err(|_| provider_error())
}
fn verify(v: &Value, oid: &str, amount: i64) -> Result<()> {
    if v["client_reference_id"] != oid
        || v["amount_total"] != amount
        || v["currency"] != "usd"
        || v["mode"] != "payment"
    {
        return Err(provider_error());
    }
    Ok(())
}
pub(super) async fn checkout(
    State(s): State<AppState>,
    headers: HeaderMap,
    Path(oid): Path<String>,
) -> Result<Json<Value>> {
    let user = principal(&s, &headers).await?;
    let origin = s
        .config
        .public_origin
        .as_deref()
        .filter(|v| v.starts_with("https://"))
        .ok_or_else(provider_error)?;
    if !available() {
        return Err(invalid("未启用 Stripe"));
    }
    let mut tx = s.db.begin().await.map_err(db)?;
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    let (amount,title,reference):(i64,String,String)=sqlx::query_as("UPDATE biz_orders SET channel='stripe'
 WHERE id=? AND user_id=? AND state='pending' AND channel IN ('','stripe') AND amount>0 RETURNING amount,title,ref")
 .bind(&oid).bind(&user.user_id).fetch_optional(&mut *tx).await.map_err(db)?.ok_or_else(||conflict("订单状态不支持支付"))?;
    tx.commit().await.map_err(db)?;
    let http = client()?;
    let v = if reference.is_empty() {
        let v = response(
            http.post(BASE)
                .header("Idempotency-Key", format!("atermius-{oid}"))
                .form(&[
                    ("mode", "payment"),
                    ("client_reference_id", oid.as_str()),
                    ("success_url", &format!("{origin}/user/orders?paid={oid}")),
                    ("cancel_url", &format!("{origin}/user/orders")),
                    ("line_items[0][price_data][currency]", "usd"),
                    ("line_items[0][quantity]", "1"),
                    (
                        "line_items[0][price_data][unit_amount]",
                        &amount.to_string(),
                    ),
                    (
                        "line_items[0][price_data][product_data][name]",
                        title.as_str(),
                    ),
                ]),
        )
        .await?;
        verify(&v, &oid, amount)?;
        let session = v["id"]
            .as_str()
            .filter(|v| v.starts_with("cs_"))
            .ok_or_else(provider_error)?;
        check(sqlx::query("UPDATE biz_orders SET ref=?1 WHERE id=?2 AND channel='stripe' AND state='pending' AND (ref='' OR ref=?1)")
    .bind(session).bind(&oid).execute(&s.db).await.map_err(db)?)?;
        v
    } else {
        response(http.get(format!("{BASE}/{reference}"))).await?
    };
    verify(&v, &oid, amount)?;
    let url = v["url"]
        .as_str()
        .filter(|v| v.starts_with("https://checkout.stripe.com/"))
        .ok_or_else(|| conflict("此支付已结束，请同步订单"))?;
    Ok(Json(json!({"url":url})))
}
async fn reconcile(s: &AppState, oid: &str, reference: &str, amount: i64) -> Result<String> {
    let v = response(
        client()?
            .get(format!("{BASE}/{reference}"))
            .query(&[("expand[]", "payment_intent.latest_charge")]),
    )
    .await?;
    verify(&v, oid, amount)?;
    if v["id"] != reference {
        return Err(provider_error());
    }
    let mut tx = s.db.begin().await.map_err(db)?;
    let status: String = sqlx::query_scalar(
        "UPDATE biz_orders SET ref=ref WHERE id=? AND ref=? AND channel='stripe' RETURNING state",
    )
    .bind(oid)
    .bind(reference)
    .fetch_one(&mut *tx)
    .await
    .map_err(db)?;
    let charge = &v["payment_intent"]["latest_charge"];
    let mut result = status.as_str();
    if v["payment_status"] == "paid"
        && charge["amount_refunded"] == amount
        && charge["refunded"] == true
    {
        if status == "paid" {
            orders::refund(&mut tx, oid, "Stripe 全额退款", true).await?;
            result = "refunded";
        } else if status == "pending" {
            orders::cancel(&mut tx, oid, None, true).await?;
            result = "cancelled";
        }
    } else if status == "pending" {
        if v["payment_status"] == "paid" && charge["amount_refunded"] == 0 && charge["paid"] == true
        {
            orders::settle(&mut tx, oid, "stripe", reference).await?;
            result = "paid";
        } else if v["status"] == "expired" && v["payment_status"] == "unpaid" {
            orders::cancel(&mut tx, oid, None, true).await?;
            result = "cancelled";
        }
    }
    tx.commit().await.map_err(db)?;
    Ok(result.to_owned())
}
pub(super) async fn sync(
    State(s): State<AppState>,
    headers: HeaderMap,
    Path(oid): Path<String>,
) -> Result<Json<Value>> {
    let user = principal(&s, &headers).await?;
    let mut tx = s.db.begin().await.map_err(db)?;
    let (owner, reference, amount): (String, String, i64) = sqlx::query_as(
        "SELECT user_id,ref,amount FROM biz_orders WHERE id=? AND channel='stripe' AND ref!=''",
    )
    .bind(&oid)
    .fetch_optional(&mut *tx)
    .await
    .map_err(db)?
    .ok_or_else(ApiError::not_found)?;
    if owner == user.user_id {
        crate::require_active_session_device_read_tx(&mut tx, &user).await?
    } else {
        admin::require_instance_admin_read_tx(&mut tx, &s, &user).await?
    }
    tx.commit().await.map_err(db)?;
    Ok(Json(
        json!({"state":reconcile(&s,&oid,&reference,amount).await?}),
    ))
}
pub(super) fn start(s: AppState) {
    if !available() {
        return;
    }
    tokio::spawn(async move {
        let mut last = 0i64;
        loop {
            tokio::time::sleep(Duration::from_secs(90)).await;
            let Ok(rows)=sqlx::query_as::<_,(i64,String,String,i64)>("SELECT rowid,id,ref,amount FROM biz_orders WHERE channel='stripe' AND ref!='' AND state='pending' AND rowid>? ORDER BY rowid LIMIT 40").bind(last).fetch_all(&s.db).await else{continue};
            if rows.is_empty() {
                last = 0;
                continue;
            }
            for (pos, oid, reference, amount) in rows {
                last = pos;
                if reconcile(&s, &oid, &reference, amount).await.is_err() {
                    tracing::warn!("Business payment sync deferred");
                }
            }
        }
    });
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn checkout_requires_exact_amount_and_reference() {
        let obj = json!({"currency":"usd","mode":"payment","amount_total":1500,"client_reference_id":"one"});
        assert!(verify(&obj, "one", 1500).is_ok());
        assert!(verify(&obj, "one", 1501).is_err());
        assert!(verify(&obj, "two", 1500).is_err());
        let mut legacy = obj.clone();
        legacy["currency"] = json!("cny");
        assert!(verify(&legacy, "one", 1500).is_err());
    }
}
