use crate::{
    cloud_tests::{Account, World},
    credential_visibility_tests::registration_body,
};
use axum::http::{HeaderMap, Method, StatusCode};
use serde_json::{Value, json};
use std::sync::Arc;

const CENTER: &str = "/api/v1/online";
const INVITE: &str = "/api/v1/online/invitations";
const DASH: &str = "/api/v1/admin/online";
const POLICY: &str = "/api/v1/admin/online/settings";

async fn setup() -> (World, Account, Account) {
    let mut w = World::new().await;
    w.state.online_enabled = true;
    Arc::make_mut(&mut w.state.config)
        .admin_usernames
        .push("reserved".into());
    let root = w.account("admin@example.test").await;
    let alice = w.account("alice").await;
    sqlx::query("UPDATE instance_meta SET setup_consumed_at='2026-01-01T00:00:00Z' WHERE id=1")
        .execute(&w.state.db)
        .await
        .unwrap();
    (w, root, alice)
}
fn policy(revision: i64, n: i64) -> Value {
    json!({"revision":revision,"member_daily":n,"instance_daily":5,"lifetime_days":3,"notice":" Maintenance "})
}
async fn enable(w: &World, root: &Account, n: i64) {
    let (status, body) = w
        .bearer(root, Method::PUT, POLICY, Some(policy(1, n)))
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
}
async fn issue(w: &World, a: &Account) -> Value {
    let (status, v) = w.bearer(a, Method::POST, INVITE, None).await;
    assert_eq!(status, StatusCode::CREATED, "{v}");
    v
}
async fn register(w: &World, name: &str, code: &str) -> StatusCode {
    let (body, _) = registration_body(name, ("instance_invitation_token", code));
    let (status, _, _) = w
        .call(
            Method::POST,
            "/api/v1/auth/register",
            HeaderMap::new(),
            Some(body),
        )
        .await;
    status
}

#[tokio::test]
async fn opt_in_revision_checks_and_quota_races() {
    let (mut w, root, a) = setup().await;
    w.state.online_enabled = false;
    assert_eq!(
        w.bearer(&a, Method::GET, CENTER, None).await.0,
        StatusCode::NOT_FOUND
    );
    w.state.online_enabled = true;
    assert_eq!(
        w.bearer(&a, Method::POST, INVITE, None).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        w.bearer(&a, Method::GET, DASH, None).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        w.bearer(&a, Method::PUT, POLICY, Some(policy(1, 1)))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        w.bearer(&root, Method::PUT, POLICY, Some(policy(1, 101)))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    enable(&w, &root, 1).await;
    assert_eq!(
        w.bearer(&root, Method::PUT, POLICY, Some(policy(1, 2)))
            .await
            .0,
        StatusCode::CONFLICT
    );
    let (x, y) = tokio::join!(
        w.bearer(&a, Method::POST, INVITE, None),
        w.bearer(&a, Method::POST, INVITE, None)
    );
    let mut codes = [x.0.as_u16(), y.0.as_u16()];
    codes.sort();
    assert_eq!(codes, [201, 403]);
    let (_, list) = w.bearer(&a, Method::GET, CENTER, None).await;
    assert_eq!(list["notice"], "Maintenance");
    assert_eq!(list["remaining"], 0);
    assert!(list.get("settings").is_none());
    let id = list["invitations"][0]["id"].as_str().unwrap();
    let path = format!("{INVITE}/{id}/revoke");
    assert_eq!(
        w.bearer(&root, Method::POST, &path, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        w.bearer(&a, Method::POST, &path, None).await.0,
        StatusCode::OK
    );
    assert_eq!(
        w.bearer(&a, Method::POST, INVITE, None).await.0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn member_codes_never_grant_admin_email_or_reserved_names_and_redeem_once() {
    let (w, root, a) = setup().await;
    enable(&w, &root, 2).await;
    let code = issue(&w, &a).await;
    let secret = code["token"].as_str().unwrap();
    let hash: String = sqlx::query_scalar("SELECT token_hash FROM online_invitations")
        .fetch_one(&w.state.db)
        .await
        .unwrap();
    assert_eq!(hash, crate::sha256_hex(secret.as_bytes()));
    let (status, _) = w
        .bearer(
            &root,
            Method::POST,
            "/api/v1/admin/account-invitations",
            Some(json!({"username":"claimed"})),
        )
        .await;
    assert_eq!(status, StatusCode::CREATED);
    for bad in ["Reserved", "test@example.org", "claimed"] {
        assert_eq!(
            register(&w, bad, secret).await,
            StatusCode::UNAUTHORIZED,
            "{bad}"
        );
    }
    let (x, y) = tokio::join!(
        register(&w, "charlie", secret),
        register(&w, "charlotte", secret)
    );
    let mut codes = [x.as_u16(), y.as_u16()];
    codes.sort();
    assert_eq!(codes, [200, 401]);
    let (_, list) = w.bearer(&a, Method::GET, CENTER, None).await;
    assert_eq!(list["invitations"][0]["status"], "redeemed");
    assert!(list["invitations"][0].get("recipient").is_none());
    let (status, admin) = w
        .bearer(
            &root,
            Method::GET,
            &format!("{DASH}?status=redeemed&search=CHAR"),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(admin["invitations"][0]["issuer"], "alice");
    assert!(
        admin["invitations"][0]["recipient"]
            .as_str()
            .unwrap()
            .starts_with("char")
    );
    assert_eq!(admin["joined"], 1);
    for body in [list, admin] {
        assert!(!body.to_string().contains(secret));
        assert!(!body.to_string().contains(&hash));
    }
}

#[tokio::test]
async fn revocation_disable_expiry_and_global_limit_are_enforced() {
    let (w, root, a) = setup().await;
    enable(&w, &root, 8).await;
    let first = issue(&w, &a).await;
    let revoke = format!(
        "{DASH}/invitations/{}/revoke",
        first["id"].as_str().unwrap()
    );
    assert_eq!(
        w.bearer(&a, Method::POST, &revoke, None).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        w.bearer(&root, Method::POST, &revoke, None).await.0,
        StatusCode::OK
    );
    let second = issue(&w, &a).await;
    let third = issue(&w, &a).await;
    for status in ["disabled", "active"] {
        sqlx::query("UPDATE users SET status=? WHERE user_id=?")
            .bind(status)
            .bind(&a.user_id)
            .execute(&w.state.db)
            .await
            .unwrap();
    }
    let fourth = issue(&w, &root).await;
    let fifth = issue(&w, &a).await;
    assert_eq!(
        w.bearer(&root, Method::POST, INVITE, None).await.0,
        StatusCode::FORBIDDEN
    );
    sqlx::query(
        "UPDATE online_invitations SET created=unixepoch()-120,expires=unixepoch()-1,revoked=NULL WHERE id=?",
    )
    .bind(second["id"].as_str())
    .execute(&w.state.db)
    .await
    .unwrap();
    for (name, item) in [("revoked", first), ("expired", second), ("disabled", third)] {
        assert_eq!(
            register(&w, name, item["token"].as_str().unwrap()).await,
            StatusCode::UNAUTHORIZED
        );
    }
    for (rev, n) in [(2, 0), (3, 2)] {
        assert_eq!(
            w.bearer(&root, Method::PUT, POLICY, Some(policy(rev, n)))
                .await
                .0,
            StatusCode::OK
        );
    }
    for item in [fourth, fifth] {
        assert_eq!(
            register(&w, "newbie", item["token"].as_str().unwrap()).await,
            StatusCode::UNAUTHORIZED
        );
    }
}

#[tokio::test]
async fn invitation_auditor_can_read_but_only_admin_can_revoke_and_root_can_configure() {
    let (w, root, a) = setup().await;
    enable(&w, &root, 4).await;
    let code = issue(&w, &a).await;
    let path = format!("{DASH}/invitations/{}/revoke", code["id"].as_str().unwrap());
    for role in ["auditor", "admin"] {
        let staff = w.account(role).await;
        sqlx::query("INSERT INTO instance_roles(user_id,role,granted_at) VALUES(?,?,'2026-01-01T00:00:00Z')")
            .bind(&staff.user_id).bind(role).execute(&w.state.db).await.unwrap();
        assert_eq!(
            w.bearer(&staff, Method::GET, DASH, None).await.0,
            StatusCode::FORBIDDEN
        );
        sqlx::query("INSERT INTO auth_mfa(user_id,totp_seed_envelope,enabled_at,last_totp_step) VALUES(?,'seed',1,1)")
            .bind(&staff.user_id).execute(&w.state.db).await.unwrap();
        assert_eq!(
            w.bearer(&staff, Method::GET, DASH, None).await.0,
            StatusCode::OK
        );
        assert_eq!(
            w.bearer(&staff, Method::PUT, POLICY, Some(policy(2, 10)))
                .await
                .0,
            StatusCode::FORBIDDEN
        );
        let (_, own) = w.bearer(&staff, Method::GET, CENTER, None).await;
        assert_eq!(own["invitations"], json!([]));
        let status = w.bearer(&staff, Method::POST, &path, None).await.0;
        assert_eq!(
            status,
            if role == "admin" {
                StatusCode::OK
            } else {
                StatusCode::FORBIDDEN
            }
        );
    }
}

#[tokio::test]
async fn paged_history_scopes_results_and_disabled_service_refuses_redemption() {
    let (mut w, root, a) = setup().await;
    let mut v = policy(1, 25);
    v["instance_daily"] = json!(25);
    assert_eq!(
        w.bearer(&root, Method::PUT, POLICY, Some(v)).await.0,
        StatusCode::OK
    );
    for _ in 0..20 {
        issue(&w, &a).await;
    }
    let last = issue(&w, &a).await;
    let (_, first) = w.bearer(&a, Method::GET, CENTER, None).await;
    let (_, next) = w
        .bearer(&a, Method::GET, &format!("{CENTER}?offset=20"), None)
        .await;
    assert_eq!(first["invitations"].as_array().unwrap().len(), 20);
    assert_eq!(first["has_more"], true);
    assert_eq!(next["invitations"].as_array().unwrap().len(), 1);
    assert_eq!(next["has_more"], false);
    assert!(
        !first["invitations"]
            .as_array()
            .unwrap()
            .contains(&next["invitations"][0])
    );
    assert_eq!(
        w.bearer(&a, Method::GET, &format!("{CENTER}?search=alice"), None)
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    w.state.online_enabled = false;
    assert_eq!(
        register(&w, "visitor", last["token"].as_str().unwrap()).await,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test]
async fn retention_keeps_live_codes_and_recipient_deletion_does_not_reopen_redeemed_codes() {
    let (w, root, a) = setup().await;
    enable(&w, &root, 4).await;
    let first = issue(&w, &a).await;
    let live = issue(&w, &a).await;
    let token = first["token"].as_str().unwrap();
    assert_eq!(register(&w, "visitor", token).await, StatusCode::OK);
    sqlx::query("UPDATE online_invitations SET recipient=NULL WHERE id=?")
        .bind(first["id"].as_str())
        .execute(&w.state.db)
        .await
        .unwrap();
    assert_eq!(
        register(&w, "visitor2", token).await,
        StatusCode::UNAUTHORIZED
    );
    super::prune(&w.state, chrono::Utc::now().timestamp() + 1, 1)
        .await
        .unwrap();
    let (_, page) = w.bearer(&a, Method::GET, CENTER, None).await;
    assert_eq!(page["invitations"].as_array().unwrap().len(), 1);
    assert_eq!(page["invitations"][0]["id"], live["id"]);
}
