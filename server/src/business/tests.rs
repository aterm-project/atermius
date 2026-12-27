use super::*;
use crate::cloud_tests::{Account, World};
use axum::http::{HeaderValue, Method};

async fn world() -> (World, Account, Account, Account) {
    let mut w = World::new().await;
    w.state.online_enabled = true;
    let root = w.account("admin@example.test").await;
    let alice = w.account("alice").await;
    let bob = w.account("bob").await;
    (w, root, alice, bob)
}
async fn act(w: &World, a: &Account, mut value: Value) -> (StatusCode, Value) {
    if value.get("currency").is_none() {
        value["currency"] = json!("USD");
    }
    if value.get("request").is_none() {
        value["request"] = json!(id())
    }
    w.bearer(a, Method::POST, "/api/v1/business/act", Some(value))
        .await
}
async fn ok(w: &World, a: &Account, v: Value) -> Value {
    let (s, body) = act(w, a, v.clone()).await;
    assert_eq!(s, StatusCode::OK, "{v} {body}");
    body
}
async fn get(w: &World, a: &Account, page: &str) -> Value {
    let (s, v) = w
        .bearer(a, Method::GET, &format!("/api/v1/business/{page}"), None)
        .await;
    assert_eq!(s, StatusCode::OK, "{page} {v}");
    v
}
async fn create_plan(w: &World, r: &Account) -> Value {
    ok(
        w,
        r,
        json!({"action":"plan_save","name":"Pro","price":900,"days":30,"vaults":80,"active":true}),
    )
    .await;
    get(w, r, "view/plans?admin=true").await["items"][0]["id"].clone()
}
#[tokio::test]
async fn coverage_permissions_and_portal_cookie() {
    let (w, r, a, b) = world().await;
    for page in [
        "overview",
        "users",
        "groups",
        "plans",
        "codes",
        "orders",
        "ledger",
        "wallets",
        "withdrawals",
        "rewards",
        "links",
        "referrals",
        "advertisers",
        "posts",
        "tickets",
        "thread",
        "audit-log",
        "reports",
    ] {
        get(&w, &r, &format!("view/{page}?admin=true")).await;
        let (s, _) = w
            .bearer(
                &a,
                Method::GET,
                &format!("/api/v1/business/view/{page}?admin=true"),
                None,
            )
            .await;
        assert_eq!(s, StatusCode::FORBIDDEN, "{page}");
    }
    assert_eq!(
        act(
            &w,
            &a,
            json!({"action":"adjust","id":a.user_id,"amount":50,"note":"x"})
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    let mut h = HeaderMap::new();
    h.insert(
        header::AUTHORIZATION,
        format!("Bearer {}", a.access).parse().unwrap(),
    );
    let (status, reply, _) = w
        .call(Method::POST, "/api/v1/business/session", h, None)
        .await;
    assert_eq!(status, StatusCode::OK);
    let set = reply[header::SET_COOKIE].to_str().unwrap();
    assert!(set.contains("HttpOnly") && set.contains("Secure") && set.contains("SameSite=Strict"));
    let mut h = HeaderMap::new();
    h.insert(
        header::COOKIE,
        set.split(';').next().unwrap().parse().unwrap(),
    );
    h.insert("x-atermius-business", HeaderValue::from_static("1"));
    assert_eq!(
        w.call(Method::GET, "/api/v1/business/me", h.clone(), None)
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        w.call(Method::GET, "/api/v1/me", h.clone(), None).await.0,
        StatusCode::UNAUTHORIZED
    );
    h.insert("x-business-account", b.user_id.parse().unwrap());
    assert_eq!(
        w.call(Method::GET, "/api/v1/business/view/orders", h.clone(), None)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    h.insert("x-business-account", a.user_id.parse().unwrap());
    assert_eq!(
        w.call(Method::GET, "/api/v1/online", h.clone(), None)
            .await
            .0,
        StatusCode::OK
    );
    h.insert(header::ORIGIN, "https://other.invalid".parse().unwrap());
    assert_eq!(
        w.call(Method::GET, "/api/v1/business/me", h.clone(), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    h.remove(header::ORIGIN);
    sqlx::query("UPDATE sessions SET revoked_at='now' WHERE user_id=?")
        .bind(&a.user_id)
        .execute(&w.state.db)
        .await
        .unwrap();
    assert_eq!(
        w.call(Method::GET, "/api/v1/business/me", h, None).await.0,
        StatusCode::UNAUTHORIZED
    );
}
#[tokio::test]
async fn payment_renewal_refund_and_commission_reversal() {
    let (w, r, a, b) = world().await;
    let p = create_plan(&w, &r).await;
    sqlx::query("UPDATE biz_settings SET aff_bps=1000, hold_days=0")
        .execute(&w.state.db)
        .await
        .unwrap();
    let link = ok(
        &w,
        &b,
        json!({"action":"new_link","kind":"aff","title":"Launch","channel":"web"}),
    )
    .await;
    let (s, h, _) = w
        .call(
            Method::GET,
            link["url"].as_str().unwrap(),
            HeaderMap::new(),
            None,
        )
        .await;
    assert_eq!(s, StatusCode::FOUND);
    let mut ch = HeaderMap::new();
    ch.insert(header::COOKIE, h[header::SET_COOKIE].clone());
    let mut tx = w.state.db.begin().await.unwrap();
    attribute(&mut tx, &ch, &a.user_id, None).await.unwrap();
    tx.commit().await.unwrap();
    let m = json!({"action":"adjust","request":id(),"id":a.user_id,"amount":1000,"note":"credit"});
    ok(&w, &r, m.clone()).await;
    assert_eq!(act(&w, &r, m).await.0, StatusCode::CONFLICT);
    ok(
        &w,
        &r,
        json!({"action":"code","kind":"coupon","code":"hello","value":100,"count":2,"days":5}),
    )
    .await;
    let sale = ok(&w, &a, json!({"action":"plan","plan":p,"code":"Hello"})).await;
    assert_eq!(sale["amount"], 800);
    assert_eq!(get(&w, &b, "view/orders").await["items"], json!([]));
    let pay = json!({"action":"wallet","id":sale["id"]});
    assert_eq!(act(&w, &b, pay.clone()).await.0, StatusCode::NOT_FOUND);
    ok(&w, &a, pay.clone()).await;
    assert_eq!(act(&w, &a, pay).await.0, StatusCode::CONFLICT);
    let profile = &get(&w, &a, "me").await["profile"];
    assert_eq!(profile["balance"], 200);
    assert_eq!(profile["limit"], 80);
    let reward = &get(&w, &b, "view/rewards").await["items"][0];
    assert_eq!(reward["amount"], 80);
    ok(
        &w,
        &r,
        json!({"action":"reward","id":reward["id"],"approve":true}),
    )
    .await;
    assert_eq!(get(&w, &b, "me").await["profile"]["earnings"], 80);
    let next = ok(&w, &a, json!({"action":"plan","plan":p})).await;
    ok(
        &w,
        &r,
        json!({"action":"confirm","id":next["id"],"ref":"manual-123"}),
    )
    .await;
    let ends = get(&w, &a, "me").await["profile"]["ends"].as_i64().unwrap();
    assert!(ends - now() > 59 * 86400);
    ok(
        &w,
        &r,
        json!({"action":"refund","id":sale["id"],"note":"return"}),
    )
    .await;
    assert_eq!(get(&w, &b, "me").await["profile"]["earnings"], 0);
    assert_eq!(get(&w, &a, "me").await["profile"]["balance"], 1000);
    assert!(get(&w, &a, "me").await["profile"]["ends"].as_i64().unwrap() - now() <= 30 * 86400);
    assert_eq!(
        act(
            &w,
            &r,
            json!({"action":"refund","id":sale["id"],"note":"again"})
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
}
#[tokio::test]
async fn advertiser_review_gifts_wallet_and_private_tickets() {
    let (w, r, a, b) = world().await;
    let link = json!({"action":"new_link","kind":"ad","title":"Banner","channel":"site"});
    assert_eq!(act(&w, &a, link.clone()).await.0, StatusCode::FORBIDDEN);
    ok(
        &w,
        &a,
        json!({"action":"apply","name":"Alice","contact":"a@example.test","description":"blog"}),
    )
    .await;
    ok(
        &w,
        &r,
        json!({"action":"decide","id":a.user_id,"state":"approved","previous":"pending"}),
    )
    .await;
    ok(&w, &a, link).await;
    let gift = ok(
        &w,
        &r,
        json!({"action":"code","kind":"gift","days":30,"value":300}),
    )
    .await;
    let card_number = gift["code"].as_str().unwrap();
    for page in [
        "view/audit-log?admin=true",
        "view/codes?admin=true&kind=gift",
    ] {
        let history = get(&w, &r, page).await.to_string().to_ascii_uppercase();
        assert!(
            !history.contains(card_number),
            "one-use card leaked into {page}"
        );
    }
    let redeem = json!({"action":"redeem","code":gift["code"]});
    ok(&w, &a, redeem.clone()).await;
    assert_eq!(act(&w, &b, redeem).await.0, StatusCode::BAD_REQUEST);
    sqlx::query("UPDATE biz_settings SET transfer_enabled=1")
        .execute(&w.state.db)
        .await
        .unwrap();
    ok(
        &w,
        &a,
        json!({"action":"transfer","recipient":"bob","amount":120}),
    )
    .await;
    assert_eq!(get(&w, &a, "me").await["profile"]["balance"], 180);
    assert_eq!(get(&w, &b, "me").await["profile"]["balance"], 120);
    ok(
        &w,
        &a,
        json!({"action":"ticket","title":"Help","body":"personal"}),
    )
    .await;
    let tid = get(&w, &a, "view/tickets").await["items"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(
        get(&w, &b, &format!("view/thread?thread={tid}")).await["items"],
        json!([])
    );
    assert_eq!(
        act(&w, &b, json!({"action":"reply","id":tid,"body":"hello"}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    ok(
        &w,
        &r,
        json!({"action":"staff_reply","id":tid,"body":"reply"}),
    )
    .await;
    assert_eq!(
        get(&w, &a, &format!("view/thread?thread={tid}")).await["items"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
}

#[tokio::test]
async fn manual_receipts_payout_rejection_and_coupon_release() {
    let (w, r, a, b) = world().await;
    let p = create_plan(&w, &r).await;
    ok(&w,&r,json!({"action":"settings","revision":1,"channel":"bank","instructions":"private","transfer_enabled":true,"withdrawal_enabled":true,"aff_bps":1500,"ad_bps":1800,"minimum":50,"signup":30,"hold_days":0})).await;
    ok(
        &w,
        &r,
        json!({"action":"code","kind":"coupon","code":"RETRY","count":1,"value":60,"days":5}),
    )
    .await;
    let first = ok(&w, &a, json!({"action":"plan","plan":p,"code":"RETRY"})).await;
    ok(&w, &a, json!({"action":"cancel","id":first["id"]})).await;
    let second = ok(&w, &a, json!({"action":"plan","plan":p,"code":"RETRY"})).await;
    assert_eq!(second["amount"], 840);
    let recharge = ok(&w, &a, json!({"action":"recharge","amount":1000})).await;
    ok(
        &w,
        &a,
        json!({"action":"submit","id":recharge["id"],"ref":"my reference"}),
    )
    .await;
    let pay = json!({"action":"confirm","id":recharge["id"],"ref":"paid-1"});
    assert_eq!(act(&w, &a, pay.clone()).await.0, StatusCode::FORBIDDEN);
    ok(&w, &r, pay).await;
    assert_eq!(get(&w, &a, "me").await["profile"]["balance"], 1000);
    assert_eq!(
        act(
            &w,
            &r,
            json!({"action":"confirm","id":second["id"],"ref":"paid-1"})
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    let mut tx = w.state.db.begin().await.unwrap();
    orders::post_entry(
        &mut tx,
        &b.user_id,
        "earnings",
        500,
        "commission",
        "earned",
        "",
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();
    ok(
        &w,
        &b,
        json!({"action":"withdraw","destination":"wire","amount":300}),
    )
    .await;
    assert_eq!(get(&w, &b, "me").await["profile"]["earnings"], 200);
    let withdrawal = get(&w, &r, "view/withdrawals?admin=true").await["items"][0]["id"].clone();
    ok(
        &w,
        &r,
        json!({"action":"payout","id":withdrawal,"approve":false,"note":"invalid"}),
    )
    .await;
    assert_eq!(get(&w, &b, "me").await["profile"]["earnings"], 500);
    assert_eq!(
        act(
            &w,
            &r,
            json!({"action":"payout","id":withdrawal,"approve":true,"note":"ref"})
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
}

#[tokio::test]
async fn advertising_spend_attribution_and_first_vs_repeat_commissions() {
    let (w, r, a, b) = world().await;
    let p = create_plan(&w, &r).await;
    ok(
        &w,
        &a,
        json!({"action":"apply","name":"Publisher","contact":"contact","description":"News"}),
    )
    .await;
    ok(
        &w,
        &r,
        json!({"action":"decide","id":a.user_id,"state":"approved","previous":"pending"}),
    )
    .await;
    let terms = json!({"signup":100,"tiers":[[2,200]],"daily":10,"monthly":300,"first":1000,"repeat":500,"hold_days":0,"term_days":90});
    ok(
        &w,
        &r,
        json!({"action":"terms","id":a.user_id,"terms":terms}),
    )
    .await;
    let link = ok(
        &w,
        &a,
        json!({"action":"new_link","kind":"ad","title":"Ad","channel":"site"}),
    )
    .await;
    let path = link["url"].as_str().unwrap();
    let code = path.strip_prefix("/r/").unwrap();
    ok(
        &w,
        &r,
        json!({"action":"landing","id":code,"landing":"/user/store"}),
    )
    .await;
    assert_eq!(
        act(
            &w,
            &r,
            json!({"action":"landing","id":code,"landing":"https://invalid.example"})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (s, h, _) = w.call(Method::GET, path, HeaderMap::new(), None).await;
    assert_eq!(s, StatusCode::FOUND);
    assert_eq!(h[header::LOCATION], "/user/store");
    let mut cookies = HeaderMap::new();
    cookies.insert(header::COOKIE, h[header::SET_COOKIE].clone());
    let c = w.account("charlie").await;
    let d = w.account("dave").await;
    for referral in [&b, &c, &d] {
        let mut tx = w.state.db.begin().await.unwrap();
        attribute(&mut tx, &cookies, &referral.user_id, None)
            .await
            .unwrap();
        tx.commit().await.unwrap();
    }
    let me = get(&w, &a, "me").await;
    assert_eq!(me["profile"]["ad_usage"], json!([2, 300, 2]));
    assert_eq!(me["profile"]["invited"], 3);
    let first = ok(&w, &b, json!({"action":"plan","plan":p})).await;
    let next = ok(&w, &b, json!({"action":"plan","plan":p})).await;
    for (sale, amount) in [(first, 90), (next, 45)] {
        ok(
            &w,
            &r,
            json!({"action":"confirm","id":sale["id"],"ref":sale["id"]}),
        )
        .await;
        let value: i64 = sqlx::query_scalar("SELECT amount FROM biz_rewards WHERE ref=?")
            .bind(sale["id"].as_str())
            .fetch_one(&w.state.db)
            .await
            .unwrap();
        assert_eq!(value, amount);
    }
}

#[tokio::test]
async fn usd_catalog_is_idempotent_and_honors_admin_edits() {
    let (mut w, root, a, _) = world().await;
    std::sync::Arc::make_mut(&mut w.state.config).relay_max_connections_per_user = 64;
    w.state.vault_limits.max_vaults_per_user = 5;
    let mut tx = w.state.db.begin().await.unwrap();
    catalog::initialize(&mut tx).await.unwrap();
    tx.commit().await.unwrap();
    let rows = get(&w, &a, "view/plans").await;
    assert_eq!(rows["currency"], "USD");
    let plans = rows["items"].as_array().unwrap();
    assert_eq!(plans.len(), 6);
    for (family, price, vaults, connections) in [
        ("pro", 300, 25, 16),
        ("team", 900, 75, 32),
        ("business", 2900, 200, 64),
    ] {
        for (days, total) in [(30, price), (365, price * 10)] {
            let plan = plans
                .iter()
                .find(|r| r["family"] == family && r["days"] == days)
                .unwrap();
            assert_eq!(plan["price"], total);
            assert_eq!(plan["vaults"], vaults);
            assert_eq!(plan["connections"], connections);
            assert_eq!(plan["currency"], "USD");
        }
    }
    assert_eq!(
        act(
            &w,
            &a,
            json!({"action":"plan","plan":"usd-pro-30","currency":"CNY"})
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    ok(&w,&root,json!({"action":"plan_save","id":"usd-pro-30","name":"Pro 30","price":400,"days":30,"vaults":40,"connections":18,"active":false})).await;
    let mut tx = w.state.db.begin().await.unwrap();
    catalog::initialize(&mut tx).await.unwrap();
    tx.commit().await.unwrap();
    assert_eq!(
        get(&w, &a, "view/plans").await["items"]
            .as_array()
            .unwrap()
            .len(),
        5
    );
    let all = get(&w, &root, "view/plans?admin=true").await;
    assert_eq!(all["items"][0]["price"], 400);
    assert_eq!(all["items"][0]["connections"], 18);
    assert_eq!(all["items"][0]["family"], "pro");
}

#[tokio::test]
async fn usd_entitlements_renew_across_terms_and_revert_on_refund() {
    let (mut w, root, a, b) = world().await;
    std::sync::Arc::make_mut(&mut w.state.config).relay_max_connections_per_user = 64;
    w.state.vault_limits.max_vaults_per_user = 5;
    let mut tx = w.state.db.begin().await.unwrap();
    catalog::initialize(&mut tx).await.unwrap();
    tx.commit().await.unwrap();
    assert_eq!(relay_limit(&w.state, &a.user_id).await.unwrap(), 8);
    let sale = ok(&w, &a, json!({"action":"plan","plan":"usd-pro-30"})).await;
    assert_eq!(sale["amount"], 300);
    assert_eq!(relay_limit(&w.state, &a.user_id).await.unwrap(), 8);
    ok(
        &w,
        &root,
        json!({"action":"confirm","id":sale["id"],"ref":"confirmed-1"}),
    )
    .await;
    assert_eq!(relay_limit(&w.state, &a.user_id).await.unwrap(), 16);
    let long = ok(
        &w,
        &root,
        json!({"action":"grant","plan":"usd-pro-365","user":a.user_id}),
    )
    .await;
    let me = get(&w, &a, "me").await;
    let profile = &me["profile"];
    assert_eq!(profile["settings"]["currency"], "USD");
    assert_eq!(profile["connections"], 16);
    assert_eq!(profile["limit"], 25);
    assert!(profile["ends"].as_i64().unwrap() - now() > 394 * 86400);
    assert_eq!(relay_limit(&w.state, &b.user_id).await.unwrap(), 8);
    ok(
        &w,
        &root,
        json!({"action":"refund","id":sale["id"],"note":"refund"}),
    )
    .await;
    let me = get(&w, &a, "me").await;
    let duration = me["profile"]["ends"].as_i64().unwrap() - now();
    assert!(duration > 364 * 86400 && duration <= 365 * 86400);
    assert_eq!(relay_limit(&w.state, &a.user_id).await.unwrap(), 16);
    std::sync::Arc::make_mut(&mut w.state.config).relay_max_connections_per_user = 12;
    assert_eq!(relay_limit(&w.state, &a.user_id).await.unwrap(), 12);
    ok(
        &w,
        &root,
        json!({"action":"refund","id":long["id"],"note":"undo grant"}),
    )
    .await;
    assert_eq!(relay_limit(&w.state, &a.user_id).await.unwrap(), 8);
    assert_eq!(get(&w, &a, "me").await["profile"]["limit"], 5);
}
