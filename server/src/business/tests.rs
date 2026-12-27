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

async fn metered() -> (World, Account, Account, Account) {
    let (mut w, r, a, b) = world().await;
    w.state.subscriptions = true;
    w.state.vault_limits.max_vaults_per_user = 1;
    std::sync::Arc::make_mut(&mut w.state.config).relay_max_connections_per_user = 64;
    let mut tx = w.state.db.begin().await.unwrap();
    catalog::initialize(&mut tx).await.unwrap();
    access::install(&mut tx).await.unwrap();
    access::install(&mut tx).await.unwrap();
    tx.commit().await.unwrap();
    (w, r, a, b)
}
async fn grant(w: &World, r: &Account, a: &Account, sku: &str) -> String {
    ok(w, r, json!({"action":"grant","plan":sku,"user":a.user_id})).await["id"]
        .as_str()
        .unwrap()
        .to_owned()
}
async fn enroll_cli(w: &World, owner: &Account) -> (String, String) {
    let device = Uuid::new_v4().to_string();
    let login = Uuid::new_v4().to_string();
    let token = format!("atcli_{}", auth::random_token());
    sqlx::query("INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,created_at)
 SELECT ?,user_id,'Linux node',?,encryption_public_key,created_at FROM devices WHERE device_id=?")
 .bind(&device).bind(auth::random_token()).bind(&owner.device_id).execute(&w.state.db).await.unwrap();
    sqlx::query("INSERT INTO cli_device_logins(login_id,generation,device_name,requested_at,expires_at,next_poll_at,user_id,approver_device_id,cli_device_id,credential_version)
 VALUES(?,?,'Linux node',unixepoch(),unixepoch()+3600,0,?,?,?,1)").bind(&login).bind(&w.state.instance.generation).bind(&owner.user_id).bind(&owner.device_id).bind(&device).execute(&w.state.db).await.unwrap();
    sqlx::query(
        "UPDATE cli_device_logins SET token_hash=?,signed_in_at=unixepoch() WHERE login_id=?",
    )
    .bind(crate::sha256_hex(token.as_bytes()))
    .bind(login)
    .execute(&w.state.db)
    .await
    .unwrap();
    (device, token)
}
async fn reserve_node(w: &World, owner: &Account, device: &str) -> Result<()> {
    let mut tx = w.state.db.begin_with("BEGIN IMMEDIATE").await.map_err(db)?;
    access::advertise(&mut tx, &owner.user_id, device, true).await?;
    tx.commit().await.map_err(db)
}
#[tokio::test]
async fn free_basic_pro_and_team_http_gates_are_independent_of_admin() {
    let (w, r, a, _) = metered().await;
    let plans = get(&w, &a, "view/plans").await;
    assert_eq!(plans["items"].as_array().unwrap().len(), 9);
    let me = get(&w, &a, "me").await;
    assert_eq!(me["profile"]["subscription"]["name"], "Free");
    assert_eq!(me["profile"]["connections"], 0);
    for (path, code) in [
        ("auth/cli-device/inspect", "BASIC_REQUIRED"),
        ("remote/control-tickets", "BASIC_REQUIRED"),
        ("relay/tickets", "BASIC_REQUIRED"),
        ("vaults/v/cloud-ssh", "PRO_REQUIRED"),
        ("vaults/v/cloud-ssh/probe", "PRO_REQUIRED"),
        ("vaults/v/terminal-sessions", "BUSINESS_REQUIRED"),
        ("vaults/v/invitations", "BUSINESS_REQUIRED"),
        ("orgs", "BUSINESS_REQUIRED"),
    ] {
        let (status, v) = w
            .bearer(
                &a,
                Method::POST,
                &format!("/api/v1/{path}"),
                Some(json!({"user_code":"AAAA-BBBB"})),
            )
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{path} {v}");
        assert_eq!(v["error"]["code"], code, "{path} {v}");
    }
    assert_eq!(
        act(&w, &a, json!({"action":"plan","plan":"headless-1"}))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    grant(&w, &r, &a, "usd-pro-30").await;
    assert_eq!(
        get(&w, &a, "me").await["profile"]["subscription"]["name"],
        "Basic"
    );
    let (status, _) = w
        .bearer(
            &a,
            Method::POST,
            "/api/v1/vaults/v/cloud-ssh",
            Some(json!({})),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    grant(&w, &r, &a, "usd-team-30").await;
    let ent = get(&w, &a, "me").await;
    assert_eq!(ent["profile"]["subscription"]["nodes"], 5);
    assert!(ent["role"].is_null());
    assert_eq!(
        w.bearer(
            &a,
            Method::POST,
            "/api/v1/orgs",
            Some(json!({"name":"work"}))
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    ok(
        &w,
        &a,
        json!({"action":"resource_request","name":"Tools","kind":"vm","region":"Tokyo"}),
    )
    .await;
    let resources = get(&w, &a, "view/resources").await;
    assert_eq!(resources["items"][0]["state"], "requested");
    let rid = &resources["items"][0]["id"];
    ok(&w,&r,json!({"action":"resource_decide","id":rid,"state":"active","endpoint":"ssh://jump.example.org:22"})).await;
    assert_eq!(
        get(&w, &a, "view/resources").await["items"][0]["state"],
        "active"
    );
}
#[tokio::test]
async fn concurrent_slots_reconnect_pause_addon_and_expiry() {
    let (w, r, a, b) = metered().await;
    let base = grant(&w, &r, &a, "usd-pro-30").await;
    let (one, one_token) = enroll_cli(&w, &a).await;
    let (two, _) = enroll_cli(&w, &a).await;
    let (a1, a2) = tokio::join!(reserve_node(&w, &a, &one), reserve_node(&w, &a, &two));
    assert_ne!(a1.is_ok(), a2.is_ok(), "{a1:?} {a2:?}");
    let (selected, blocked) = if a1.is_ok() {
        (&one, &two)
    } else {
        (&two, &one)
    };
    reserve_node(&w, &a, selected).await.unwrap();
    assert!(access::target(&w.state, &a.user_id, blocked).await.is_err());
    assert_eq!(
        get(&w, &a, "view/nodes").await["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        act(&w, &b, json!({"action":"node_pause","id":selected}))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    ok(&w, &a, json!({"action":"node_pause","id":selected})).await;
    assert!(reserve_node(&w, &a, selected).await.is_err());
    reserve_node(&w, &a, blocked).await.unwrap();
    assert_eq!(
        act(&w, &a, json!({"action":"node_resume","id":selected}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    let pack = grant(&w, &r, &a, "headless-1").await;
    ok(&w, &a, json!({"action":"node_resume","id":selected})).await;
    let ent = get(&w, &a, "me").await;
    assert_eq!(ent["profile"]["subscription"]["used"], 2);
    assert_eq!(ent["profile"]["subscription"]["nodes"], 2);
    let mut headers = HeaderMap::new();
    headers.insert(
        header::AUTHORIZATION,
        format!("Bearer {one_token}").parse().unwrap(),
    );
    assert!(auth::authenticate(&w.state, &headers).await.is_ok());
    for id in [pack, base] {
        ok(&w, &r, json!({"action":"refund","id":id,"note":"undo"})).await;
    }
    assert_eq!(
        auth::authenticate(&w.state, &headers)
            .await
            .unwrap_err()
            .body
            .code,
        "BASIC_REQUIRED"
    );
    assert!(
        access::target(&w.state, &a.user_id, selected)
            .await
            .is_err()
    );
    ok(&w, &a, json!({"action":"node_revoke","id":selected})).await;
    assert_eq!(
        get(&w, &a, "view/nodes").await["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}
#[tokio::test]
async fn seats_require_consent_share_quota_and_remove_access() {
    let (w, r, a, b) = metered().await;
    let c = w.account("charlie").await;
    let d = w.account("dave").await;
    grant(&w, &r, &a, "usd-business-30").await;
    for user in ["bob", "charlie"] {
        ok(&w, &a, json!({"action":"seat_invite","username":user})).await;
    }
    assert_eq!(
        act(&w, &a, json!({"action":"seat_invite","username":"dave"}))
            .await
            .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        get(&w, &b, "me").await["profile"]["subscription"]["tier"],
        0
    );
    ok(&w, &b, json!({"action":"seat_accept","id":a.user_id})).await;
    let me = get(&w, &b, "me").await;
    assert_eq!(me["profile"]["subscription"]["nodes"], 20);
    assert_eq!(me["profile"]["connections"], 64);
    assert_eq!(me["profile"]["limit"], 200);
    assert!(me["role"].is_null());
    let (dev, _) = enroll_cli(&w, &a).await;
    reserve_node(&w, &a, &dev).await.unwrap();
    assert_eq!(get(&w, &b, "view/nodes").await["items"], json!([]));
    ok(
        &w,
        &a,
        json!({"action":"node_share","id":dev,"endpoint":"ssh://office.example.org:22"}),
    )
    .await;
    assert_eq!(get(&w, &b, "view/nodes").await["items"][0]["id"], dev);
    assert_eq!(get(&w, &c, "view/nodes").await["items"], json!([]));
    assert_eq!(get(&w, &d, "view/seats").await["items"], json!([]));
    ok(&w, &a, json!({"action":"seat_remove","id":b.user_id})).await;
    assert_eq!(
        get(&w, &b, "me").await["profile"]["subscription"]["tier"],
        0
    );
    assert_eq!(get(&w, &b, "view/nodes").await["items"], json!([]));
}

#[tokio::test]
async fn hosted_tools_have_narrow_scope_and_expire_with_the_plan() {
    let (w, r, a, b) = metered().await;
    let issue = json!({"action":"token_issue","label":"read-only","days":30});
    assert_eq!(act(&w, &a, issue.clone()).await.0, StatusCode::FORBIDDEN);
    let grant = grant(&w, &r, &a, "usd-team-30").await;
    let (node, _) = enroll_cli(&w, &a).await;
    reserve_node(&w, &a, &node).await.unwrap();
    ok(&w, &a, json!({"action":"check_set","id":node,"minutes":5})).await;
    agents::tick(&w.state).await.unwrap();
    assert_eq!(
        get(&w, &a, "view/checks").await["items"][0]["state"],
        "offline"
    );
    assert_eq!(get(&w, &b, "view/checks").await["items"], json!([]));
    let response = ok(&w, &a, issue).await;
    let token = response["code"].as_str().unwrap();
    assert!(!get(&w, &a, "view/tokens").await.to_string().contains(token));
    let mut h = HeaderMap::new();
    h.insert(
        header::AUTHORIZATION,
        format!("Bearer {token}").parse().unwrap(),
    );
    assert_eq!(
        w.call(Method::GET, "/api/v1/me", h.clone(), None).await.0,
        StatusCode::UNAUTHORIZED
    );
    let rpc = json!({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nodes_list","arguments":{}}});
    let (status, _, reply) = w
        .call(
            Method::POST,
            "/api/v1/business/mcp",
            h.clone(),
            Some(rpc.clone()),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{reply}");
    assert!(
        reply["result"]["content"][0]["text"]
            .as_str()
            .unwrap()
            .contains("Linux node")
    );
    assert_eq!(
        get(&w, &a, "view/events").await["items"][0]["action"],
        "nodes_list"
    );
    ok(
        &w,
        &r,
        json!({"action":"refund","id":grant,"note":"cancel"}),
    )
    .await;
    assert_eq!(
        w.call(Method::POST, "/api/v1/business/mcp", h, Some(rpc))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn plan_expiry_is_rechecked_before_redeeming_a_cli_login() {
    let (w, r, a, _) = metered().await;
    let sale = grant(&w, &r, &a, "usd-pro-30").await;
    let secret = auth::random_token();
    sqlx::query("INSERT INTO cli_device_logins(login_id,generation,device_code_hash,device_name,requested_at,expires_at,next_poll_at,user_id)
   VALUES(?,?,?,'host',unixepoch(),unixepoch()+120,0,?)")
   .bind(id()).bind(&w.state.instance.generation).bind(crate::sha256_hex(secret.as_bytes())).bind(&a.user_id).execute(&w.state.db).await.unwrap();
    sqlx::query("UPDATE biz_orders SET ends=unixepoch() WHERE id=?")
        .bind(sale)
        .execute(&w.state.db)
        .await
        .unwrap();
    let (status, _, body) = w
        .call(
            Method::POST,
            "/api/v1/auth/cli-device/poll",
            HeaderMap::new(),
            Some(json!({"device_code":secret})),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(body["error"]["code"], "BASIC_REQUIRED");
}

#[tokio::test]
async fn sponsored_agent_requires_approval_and_never_lists_private_nodes() {
    let (w, r, a, b) = metered().await;
    grant(&w, &r, &a, "usd-business-30").await;
    ok(&w, &a, json!({"action":"seat_invite","username":"bob"})).await;
    ok(&w, &b, json!({"action":"seat_accept","id":a.user_id})).await;
    let (dev, _) = enroll_cli(&w, &a).await;
    reserve_node(&w, &a, &dev).await.unwrap();
    let issued = ok(
        &w,
        &b,
        json!({"action":"token_issue","label":"team key","days":10,"team":true}),
    )
    .await;
    let mut headers = HeaderMap::new();
    headers.insert(
        header::AUTHORIZATION,
        format!("Bearer {}", issued["code"].as_str().unwrap())
            .parse()
            .unwrap(),
    );
    let rpc = json!({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"nodes_list"}});
    let call = || {
        w.call(
            Method::POST,
            "/api/v1/business/mcp",
            headers.clone(),
            Some(rpc.clone()),
        )
    };
    assert_eq!(call().await.0, StatusCode::UNAUTHORIZED);
    let key = get(&w, &a, "view/tokens").await["items"][0]["id"].clone();
    assert!(
        !act(&w, &b, json!({"action":"token_approve","id":key}))
            .await
            .0
            .is_success()
    );
    ok(&w, &a, json!({"action":"token_approve","id":key})).await;
    assert_eq!(call().await.2["result"]["content"][0]["text"], "[]");
    ok(
        &w,
        &a,
        json!({"action":"node_share","id":dev,"endpoint":"ssh://node.example.org"}),
    )
    .await;
    let records = call().await.2.to_string();
    assert!(records.contains("Linux node") && !records.contains("node.example.org"));
    ok(&w, &a, json!({"action":"seat_remove","id":b.user_id})).await;
    assert_eq!(call().await.0, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn campaign_destinations_use_localized_static_pages_and_keep_the_source_cookie(){
    use std::sync::Arc;
    let (mut w,r,a,_)=world().await;
    let web=w.state.config.data_dir.join("public");
    std::fs::create_dir_all(web.join("cloud/zh/pricing")).unwrap();
    std::fs::write(web.join("index.html"),"workspace").unwrap();
    std::fs::write(web.join("cloud/zh/pricing/index.html"),"plans").unwrap();
    std::fs::write(web.join("sitemap.xml"),"<urlset/>").unwrap();
    Arc::make_mut(&mut w.state.config).web_dir=Some(web);
    let target="/cloud/zh/pricing/";
    let link=ok(&w,&a,json!({"action":"new_link","title":"Sale","channel":"blog","kind":"aff","landing":target})).await;
    let path=link["url"].as_str().unwrap();
    let id=path.strip_prefix("/r/").unwrap();
    let (s,h,_)=w.call(Method::GET,path,HeaderMap::new(),None).await;
    assert_eq!(s,StatusCode::FOUND);
    assert_eq!(h[header::LOCATION],target);
    assert!(h.contains_key(header::SET_COOKIE));
    assert_eq!(h[header::CACHE_CONTROL],"no-store");
    assert_eq!(get(&w,&a,"view/links").await["items"][0]["landing"],target);
    for bad in ["/cloud/../","//evil.invalid/","/cloud/not-found/","/cloud/%2e%2e/","/cloud//zh/pricing/"]{
        assert_eq!(act(&w,&r,json!({"action":"landing","id":id,"landing":bad})).await.0,StatusCode::BAD_REQUEST);
    }
    let (s,h,_)=w.call(Method::GET,target,HeaderMap::new(),None).await;
    assert_eq!(s,StatusCode::OK);
    assert!(!h.contains_key("x-robots-tag"));
    let (s,h,_)=w.call(Method::GET,"/cloud/zh/pricing?utm_source=link",HeaderMap::new(),None).await;
    assert_eq!(s,StatusCode::PERMANENT_REDIRECT);
    assert_eq!(h[header::LOCATION],"/cloud/zh/pricing/?utm_source=link");
    assert_eq!(w.call(Method::GET,"/cloud/missing/",HeaderMap::new(),None).await.0,StatusCode::NOT_FOUND);
    assert_eq!(w.call(Method::GET,"/sitemap.xml",HeaderMap::new(),None).await.1[header::CONTENT_TYPE],"application/xml; charset=utf-8");
    assert_eq!(w.call(Method::GET,"/settings",HeaderMap::new(),None).await.1["x-robots-tag"],"noindex");
}
