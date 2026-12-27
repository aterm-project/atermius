//! Every admin route against every role, through the real router.
use std::sync::Arc;

use axum::http::{Method, StatusCode};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use serde_json::{Value, json};
use uuid::Uuid;

use super::InstanceCapability as C;
use crate::cloud_tests::{Account, World};

fn password() -> String {
    URL_SAFE_NO_PAD.encode([0x37_u8; 32])
}

fn wrong_password() -> String {
    URL_SAFE_NO_PAD.encode([0x38_u8; 32])
}

async fn world() -> World {
    let mut world = World::new().await;
    let limits = &mut Arc::make_mut(&mut world.state.config).auth_rate_limits;
    limits.recovery_complete_user_limit = 100;
    limits.recovery_complete_pair_limit = 100;
    limits.login_user_limit = 10_000;
    limits.login_pair_limit = 10_000;
    limits.login_ip_limit = 10_000;
    exec(&world, "UPDATE instance_meta SET setup_consumed_at='2026-01-01T00:00:00Z' WHERE id=1", &[]).await;
    world
}

async fn exec(world: &World, sql: &str, binds: &[&str]) {
    let mut query = sqlx::query(sql);
    for bind in binds {
        query = query.bind(*bind);
    }
    query.execute(&world.state.db).await.unwrap();
}

async fn count(world: &World, sql: &str, bind: &str) -> i64 {
    sqlx::query_scalar(sql).bind(bind).fetch_one(&world.state.db).await.unwrap()
}

async fn account(world: &World, name: &str) -> Account {
    let account = world.account(name).await;
    static HASH: std::sync::OnceLock<(String, String)> = std::sync::OnceLock::new();
    let (hash, salt) = HASH.get_or_init(|| crate::auth::password_hash(&password()).unwrap());
    exec(
        world,
        "INSERT INTO auth_credentials(user_id,login_verifier_hash,verifier_salt,kdf_json,account_key_envelope) VALUES(?,?,?,'{}','{}')",
        &[&account.user_id, hash, salt],
    )
    .await;
    account
}

async fn enable_mfa(world: &World, user_id: &str) {
    exec(
        world,
        "INSERT INTO auth_mfa(user_id,totp_seed_envelope,enabled_at,last_totp_step) VALUES(?,'seed',1,1)",
        &[user_id],
    )
    .await;
}

async fn grant(world: &World, user_id: &str, role: &str) {
    exec(
        world,
        "INSERT INTO instance_roles(user_id,role,granted_at) VALUES(?,?,'2026-01-01T00:00:00Z')",
        &[user_id, role],
    )
    .await;
}

struct Cast {
    root: Account,
    admin: Account,
    unprotected: Account,
    auditor: Account,
    member: Account,
    disabled: Account,
}

async fn cast(world: &World) -> Cast {
    let root = account(world, "admin@example.test").await;
    let admin = account(world, "stored-admin@example.test").await;
    let unprotected = account(world, "no-mfa@example.test").await;
    let auditor = account(world, "auditor@example.test").await;
    let member = account(world, "member@example.test").await;
    let disabled = account(world, "gone@example.test").await;
    for (account, role) in [(&admin, "admin"), (&unprotected, "admin"), (&auditor, "auditor"), (&disabled, "admin")] {
        grant(world, &account.user_id, role).await;
    }
    for account in [&admin, &auditor, &disabled] {
        enable_mfa(world, &account.user_id).await;
    }
    exec(world, "UPDATE users SET status='disabled' WHERE user_id=?", &[&disabled.user_id]).await;
    Cast { root, admin, unprotected, auditor, member, disabled }
}

/// Organization owned by root, with `member` in it.
async fn organization(world: &World, owner: &Account, others: &[(&Account, &str)]) -> String {
    let org_id = Uuid::new_v4().to_string();
    exec(
        world,
        "INSERT INTO cloud_organizations(org_id,name,name_key,created_by,created_at) VALUES(?,?,?,?,'2026-01-01T00:00:00Z')",
        &[&org_id, &org_id, &org_id, &owner.user_id],
    )
    .await;
    for (account, role) in std::iter::once((owner, "owner")).chain(others.iter().copied()) {
        add_member(world, &org_id, &account.user_id, role).await;
    }
    org_id
}

async fn add_member(world: &World, org_id: &str, user_id: &str, role: &str) {
    exec(
        world,
        "INSERT INTO cloud_org_members(org_id,user_id,role,joined_at) VALUES(?,?,?,'2026-01-01T00:00:00Z')",
        &[org_id, user_id, role],
    )
    .await;
}

async fn attach(world: &World, org_id: &str, vault_id: &str, by: &Account) {
    exec(
        world,
        "INSERT INTO cloud_vault_orgs(vault_id,org_id,attached_by,attached_at) VALUES(?,?,?,'2026-01-01T00:00:00Z')",
        &[vault_id, org_id, &by.user_id],
    )
    .await;
}

fn error_code(body: &Value) -> &str {
    body["error"]["code"].as_str().or_else(|| body["code"].as_str()).unwrap_or("")
}

/// Everything the admin write routes can change.
async fn state_of_world(world: &World) -> Vec<String> {
    let mut lines = Vec::new();
    for sql in [
        "SELECT user_id||username||COALESCE(email,'')||status FROM users ORDER BY 1",
        "SELECT session_id||COALESCE(revoked_at,'') FROM sessions ORDER BY 1",
        "SELECT org_id||user_id||role FROM cloud_org_members ORDER BY 1",
        "SELECT user_id||code_hash FROM admin_password_resets ORDER BY 1",
        "SELECT user_id||role||granted_at FROM instance_roles ORDER BY 1",
        "SELECT invitation_id||COALESCE(revoked_at,'') FROM account_invitations ORDER BY 1",
        "SELECT vault_id||quota_bytes FROM vaults ORDER BY 1",
        "SELECT vault_id||org_id FROM cloud_vault_orgs ORDER BY 1",
    ] {
        lines.extend(
            sqlx::query_scalar::<_, String>(sql)
                .fetch_all(&world.state.db)
                .await
                .unwrap(),
        );
    }
    lines
}

/// One request against freshly made targets.
async fn request(world: &World, cast: &Cast, name: &str) -> (Method, String, Option<Value>) {
    let target = account(world, &format!("t{}@example.test", Uuid::new_v4().simple())).await;
    let org = organization(world, &cast.root, &[(&target, "member")]).await;
    let session: String = sqlx::query_scalar("SELECT session_id FROM sessions WHERE user_id=?")
        .bind(&target.user_id)
        .fetch_one(&world.state.db)
        .await
        .unwrap();
    let t = &target.user_id;
    let with_password = |mut body: Value| {
        body["login_verifier"] = json!(password());
        Some(body)
    };
    match name {
        "overview" => (Method::GET, "/api/v1/admin/overview".into(), None),
        "accounts" => (Method::GET, "/api/v1/admin/accounts".into(), None),
        "sessions" => (Method::GET, format!("/api/v1/admin/accounts/{t}/sessions"), None),
        "invitations" => (Method::GET, "/api/v1/admin/account-invitations".into(), None),
        "offboarding" => (Method::GET, format!("/api/v1/admin/accounts/{t}/offboarding"), None),
        "orgs" => (Method::GET, "/api/v1/admin/organizations".into(), None),
        "org" => (Method::GET, format!("/api/v1/admin/organizations/{org}"), None),
        "vaults" => (Method::GET, "/api/v1/admin/vaults".into(), None),
        "audit" => (Method::GET, "/api/v1/admin/audit".into(), None),
        "roles" => (Method::GET, "/api/v1/admin/roles".into(), None),
        "disable" => (
            Method::PUT,
            format!("/api/v1/admin/accounts/{t}/status"),
            with_password(json!({"status": "disabled"})),
        ),
        "names" => (
            Method::PUT,
            format!("/api/v1/admin/accounts/{t}/names"),
            with_password(json!({"username": format!("renamed-{}", Uuid::new_v4().simple()), "email": null})),
        ),
        "reset" => (
            Method::POST,
            format!("/api/v1/admin/accounts/{t}/password-reset"),
            with_password(json!({})),
        ),
        "revoke-all" => (
            Method::POST,
            format!("/api/v1/admin/accounts/{t}/sessions/revoke"),
            with_password(json!({})),
        ),
        "revoke-one" => (
            Method::POST,
            format!("/api/v1/admin/accounts/{t}/sessions/{session}/revoke"),
            None,
        ),
        "invite" => (
            Method::POST,
            "/api/v1/admin/account-invitations".into(),
            Some(json!({"username": format!("new{}@example.test", Uuid::new_v4().simple())})),
        ),
        "invite-revoke" => {
            let id = Uuid::new_v4().to_string();
            exec(
                world,
                "INSERT INTO account_invitations(invitation_id,token_hash,username,created_at,expires_at) VALUES(?,?,'x@example.test','2026-01-01T00:00:00Z','2999-01-01T00:00:00Z')",
                &[&id, &id],
            )
            .await;
            (Method::POST, format!("/api/v1/admin/account-invitations/{id}/revoke"), None)
        }
        "take-over" => (
            Method::PUT,
            format!("/api/v1/admin/organizations/{org}/owner"),
            with_password(json!({"user_id": t})),
        ),
        "remove-member" => (
            Method::DELETE,
            format!("/api/v1/admin/organizations/{org}/members/{t}"),
            with_password(json!({"detach_vaults": false})),
        ),
        "quota" => {
            let vault = world.vault(&target, &[]).await;
            (Method::PUT, format!("/api/v1/admin/vaults/{vault}/quota"), Some(json!({"quota_bytes": 1_234_567_890})))
        }
        "role-set" => (
            Method::PUT,
            format!("/api/v1/admin/roles/{t}"),
            with_password(json!({"role": "auditor"})),
        ),
        "role-remove" => {
            grant(world, t, "auditor").await;
            (Method::DELETE, format!("/api/v1/admin/roles/{t}"), with_password(json!({})))
        }
        other => panic!("unknown request {other}"),
    }
}

const ROUTES: [(&str, C, bool); 22] = [
    ("overview", C::OverviewRead, false),
    ("accounts", C::AccountsRead, false),
    ("sessions", C::AccountsRead, false),
    ("invitations", C::AccountsRead, false),
    ("offboarding", C::AccountsRead, false),
    ("orgs", C::OrganizationsRead, false),
    ("org", C::OrganizationsRead, false),
    ("vaults", C::VaultsRead, false),
    ("audit", C::AuditRead, false),
    ("roles", C::OverviewRead, false),
    ("disable", C::AccountsWrite, true),
    ("names", C::AccountsWrite, true),
    ("reset", C::AccountsWrite, true),
    ("revoke-all", C::AccountsWrite, true),
    ("revoke-one", C::AccountsWrite, true),
    ("invite", C::AccountsWrite, true),
    ("invite-revoke", C::AccountsWrite, true),
    ("take-over", C::OrganizationsWrite, true),
    ("remove-member", C::OrganizationsWrite, true),
    ("quota", C::VaultsQuota, true),
    ("role-set", C::RolesWrite, true),
    ("role-remove", C::RolesWrite, true),
];

#[tokio::test]
async fn every_capability_route_against_every_role() {
    let world = world().await;
    let cast = cast(&world).await;
    let auditor_reads = [C::OverviewRead, C::AccountsRead, C::OrganizationsRead, C::VaultsRead, C::AuditRead];
    for (name, capability, writes) in ROUTES {
        let admin_may = capability != C::RolesWrite;
        let auditor_may = auditor_reads.contains(&capability);
        let mfa = "INSTANCE_ADMIN_MFA_REQUIRED";
        let required = "INSTANCE_ADMIN_REQUIRED";
        for (who, actor, refusal) in [
            ("member", &cast.member, Some((StatusCode::FORBIDDEN, required))),
            ("disabled", &cast.disabled, Some((StatusCode::UNAUTHORIZED, ""))),
            ("admin without two-step", &cast.unprotected, Some((StatusCode::FORBIDDEN, if admin_may { mfa } else { required }))),
            ("auditor", &cast.auditor, (!auditor_may).then_some((StatusCode::FORBIDDEN, required))),
            ("admin", &cast.admin, (!admin_may).then_some((StatusCode::FORBIDDEN, required))),
            ("root", &cast.root, None),
        ] {
            let (method, path, body) = request(&world, &cast, name).await;
            let before = state_of_world(&world).await;
            let (status, response) = world.bearer(actor, method, &path, body).await;
            match refusal {
                Some((expected, code)) => {
                    assert_eq!(status, expected, "{who} {name}: {response}");
                    if !code.is_empty() {
                        assert_eq!(error_code(&response), code, "{who} {name}");
                    }
                    assert_eq!(state_of_world(&world).await, before, "{who} {name} changed something");
                }
                None => {
                    assert!(status.is_success(), "{who} {name}: {status} {response}");
                    if writes {
                        assert_ne!(state_of_world(&world).await, before, "{who} {name} changed nothing");
                    }
                }
            }
            let text = response.to_string();
            for secret in ["login_verifier", "password_hash", "envelope", "token_hash", "access_hash", "totp", "public_key"] {
                assert!(!text.contains(secret), "{who} {name} leaked {secret}: {text}");
            }
        }
    }
}

#[tokio::test]
async fn routes_without_a_capability_stay_root_only() {
    let world = world().await;
    let cast = cast(&world).await;
    let id = Uuid::new_v4();
    for (method, path) in [
        (Method::GET, "/api/v1/admin/push-health".to_owned()),
        (Method::GET, "/api/v1/admin/metrics".to_owned()),
        (Method::GET, "/api/v1/admin/metrics-credential".to_owned()),
        (Method::DELETE, "/api/v1/admin/metrics-credential".to_owned()),
        (Method::GET, "/api/v1/admin/backup-status".to_owned()),
        (Method::GET, "/api/v1/admin/backup-replication".to_owned()),
        (Method::GET, "/api/v1/admin/backup-schedule".to_owned()),
        (Method::GET, "/api/v1/admin/restore-sources".to_owned()),
        (Method::GET, "/api/v1/admin/jobs".to_owned()),
        (Method::GET, "/api/v1/admin/sync-policy".to_owned()),
        (Method::GET, "/api/v1/admin/security-policy".to_owned()),
        (Method::GET, "/api/v1/admin/credential-visibility".to_owned()),
        (Method::GET, format!("/api/v1/admin/credential-escrow/accounts/{id}/vaults")),
    ] {
        for (who, actor) in [("admin", &cast.admin), ("auditor", &cast.auditor), ("member", &cast.member)] {
            let (status, body) = world.bearer(actor, method.clone(), &path, None).await;
            assert_eq!(status, StatusCode::FORBIDDEN, "{who} {path}: {body}");
            assert_eq!(error_code(&body), "INSTANCE_ADMIN_REQUIRED", "{who} {path}");
        }
        let (status, body) = world.bearer(&cast.root, method, &path, None).await;
        assert!(
            status != StatusCode::FORBIDDEN && status != StatusCode::UNAUTHORIZED,
            "root {path}: {status} {body}"
        );
    }
}

#[tokio::test]
async fn me_reports_the_role_in_effect() {
    let world = world().await;
    let cast = cast(&world).await;
    let policy = async |actor: &Account| {
        let (status, body) = world.bearer(actor, Method::GET, "/api/v1/me", None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["policy"].clone()
    };
    let root = policy(&cast.root).await;
    assert_eq!(root["instance_admin"], true);
    assert_eq!(root["instance_role"], "root");
    assert_eq!(
        root["instance_capabilities"],
        json!([
            "accounts.read", "accounts.write", "audit.read", "organizations.read", "organizations.write",
            "overview.read", "roles.write", "root", "vaults.quota", "vaults.read"
        ])
    );
    let admin = policy(&cast.admin).await;
    assert_eq!(admin["instance_admin"], false);
    assert_eq!(admin["instance_role"], "admin");
    assert!(!admin["instance_capabilities"].as_array().unwrap().contains(&json!("roles.write")));
    assert!(admin.get("instance_role_blocked").is_none());
    let auditor = policy(&cast.auditor).await;
    assert_eq!(
        auditor["instance_capabilities"],
        json!(["accounts.read", "audit.read", "organizations.read", "overview.read", "vaults.read"])
    );
    let blocked = policy(&cast.unprotected).await;
    assert_eq!(blocked["instance_role"], Value::Null);
    assert_eq!(blocked["instance_role_blocked"], "mfa");
    assert_eq!(blocked["instance_capabilities"], json!([]));
    let member = policy(&cast.member).await;
    assert_eq!(member["instance_role"], Value::Null);
    assert!(member.get("instance_role_blocked").is_none());
    let (_, instance) = world.bearer(&cast.member, Method::GET, "/api/v1/instance", None).await;
    assert!(instance["capabilities"].as_array().unwrap().contains(&json!("instance_roles_v1")));
}

#[tokio::test]
async fn role_changes_need_root_the_password_and_an_ordinary_account() {
    let world = world().await;
    let cast = cast(&world).await;
    let target = &cast.member.user_id;
    let path = format!("/api/v1/admin/roles/{target}");

    // Nobody appoints themselves.
    for (actor, expected) in [
        (&cast.admin, StatusCode::FORBIDDEN),
        (&cast.auditor, StatusCode::FORBIDDEN),
        (&cast.member, StatusCode::FORBIDDEN),
        (&cast.root, StatusCode::CONFLICT),
    ] {
        let own = format!("/api/v1/admin/roles/{}", actor.user_id);
        let (status, body) = world
            .bearer(actor, Method::PUT, &own, Some(json!({"role": "admin", "login_verifier": password()})))
            .await;
        assert_eq!(status, expected, "{body}");
    }
    for body in [json!({"role": "admin"}), json!({"role": "admin", "login_verifier": wrong_password()})] {
        let (status, response) = world.bearer(&cast.root, Method::PUT, &path, Some(body)).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{response}");
        assert_eq!(error_code(&response), "REAUTH_REQUIRED");
    }
    for body in [json!({}), json!({"login_verifier": wrong_password()})] {
        let other = format!("/api/v1/admin/roles/{}", cast.auditor.user_id);
        let (status, response) = world.bearer(&cast.root, Method::DELETE, &other, Some(body)).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{response}");
    }
    assert_eq!(count(&world, "SELECT COUNT(*) FROM instance_roles WHERE user_id=?", target).await, 0);
    assert_eq!(
        count(&world, "SELECT COUNT(*) FROM instance_roles WHERE user_id=?", &cast.auditor.user_id).await,
        1
    );

    let (status, entry) = world
        .bearer(&cast.root, Method::PUT, &path, Some(json!({"role": "admin", "login_verifier": password()})))
        .await;
    assert_eq!(status, StatusCode::OK, "{entry}");
    assert_eq!(entry["role"], "admin");
    assert_eq!(entry["mfa_enabled"], false);
    assert_eq!(entry["granted_by_username"], "admin@example.test");
    let (_, list) = world.bearer(&cast.auditor, Method::GET, "/api/v1/admin/roles", None).await;
    let roles = list["roles"].as_array().unwrap();
    assert_eq!(roles[0]["role"], "root");
    assert_eq!(roles[0]["granted_at"], Value::Null);
    assert_eq!(roles.len(), 6, "{list}");
    assert_eq!(list["two_step_available"], false, "this instance has no key for it");

    let (status, body) = world
        .bearer(&cast.root, Method::DELETE, &path, Some(json!({"login_verifier": password()})))
        .await;
    assert_eq!((status, body["removed"].as_bool()), (StatusCode::OK, Some(true)), "{body}");
    let root_path = format!("/api/v1/admin/roles/{}", cast.root.user_id);
    let (status, body) = world
        .bearer(&cast.root, Method::DELETE, &root_path, Some(json!({"login_verifier": password()})))
        .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(error_code(&body), "INSTANCE_ROLE_ROOT");
    let (_, audit) = world.bearer(&cast.root, Method::GET, "/api/v1/admin/audit", None).await;
    for action in ["instance.role_set", "instance.role_removed"] {
        assert!(audit.to_string().contains(action), "{audit}");
    }
}

#[tokio::test]
async fn a_stored_admin_cannot_touch_protected_accounts_or_mint_a_root() {
    let world = world().await;
    let cast = cast(&world).await;
    let org = organization(
        &world,
        &cast.member,
        &[(&cast.root, "member"), (&cast.auditor, "member"), (&cast.unprotected, "member")],
    )
    .await;
    let before = state_of_world(&world).await;
    let v = password();
    for target in [&cast.root, &cast.auditor, &cast.unprotected, &cast.disabled] {
        let t = &target.user_id;
        let session: String = sqlx::query_scalar("SELECT session_id FROM sessions WHERE user_id=?")
            .bind(t)
            .fetch_one(&world.state.db)
            .await
            .unwrap();
        for (method, path, body) in [
            (Method::PUT, format!("/api/v1/admin/accounts/{t}/status"), Some(json!({"status": "disabled", "login_verifier": v}))),
            (Method::PUT, format!("/api/v1/admin/accounts/{t}/status"), Some(json!({"status": "active", "login_verifier": v}))),
            (Method::POST, format!("/api/v1/admin/accounts/{t}/password-reset"), Some(json!({"login_verifier": v}))),
            (Method::POST, format!("/api/v1/admin/accounts/{t}/sessions/revoke"), Some(json!({"login_verifier": v}))),
            (Method::POST, format!("/api/v1/admin/accounts/{t}/sessions/{session}/revoke"), None),
        ] {
            let (status, response) = world.bearer(&cast.admin, method, &path, body).await;
            assert_eq!(status, StatusCode::FORBIDDEN, "{path}: {response}");
            assert_eq!(error_code(&response), "INSTANCE_ROLE_PROTECTED", "{path}");
        }
    }
    for target in [&cast.root, &cast.auditor, &cast.unprotected] {
        let path = format!("/api/v1/admin/organizations/{org}/members/{}", target.user_id);
        let (status, response) = world
            .bearer(&cast.admin, Method::DELETE, &path, Some(json!({"detach_vaults": true, "login_verifier": v})))
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{response}");
        assert_eq!(error_code(&response), "INSTANCE_ROLE_PROTECTED");
    }
    assert_eq!(state_of_world(&world).await, before);

    // Credential visibility is root's to choose; without a choice an admin invites.
    for (choice, expected) in [
        (json!("private"), StatusCode::FORBIDDEN),
        (json!("admin_visible"), StatusCode::FORBIDDEN),
        (Value::Null, StatusCode::CREATED),
    ] {
        let (status, response) = world
            .bearer(
                &cast.admin,
                Method::POST,
                "/api/v1/admin/account-invitations",
                Some(json!({"username": "new@example.test", "credential_visibility": choice})),
            )
            .await;
        assert_eq!(status, expected, "{response}");
        if expected == StatusCode::FORBIDDEN {
            assert_eq!(error_code(&response), "INSTANCE_ADMIN_REQUIRED");
        }
    }

    // The issuer is named only to a client that asks: older ones reject the key.
    let (_, listed) = world
        .bearer(&cast.admin, Method::GET, "/api/v1/admin/account-invitations", None)
        .await;
    assert!(listed["invitations"][0].get("issued_by").is_none(), "{listed}");
    let (status, listed) = world
        .bearer(&cast.admin, Method::GET, "/api/v1/admin/account-invitations?with_issuer=true", None)
        .await;
    assert_eq!(status, StatusCode::OK, "{listed}");
    let issuer: String = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(&cast.admin.user_id)
        .fetch_one(&world.state.db)
        .await
        .unwrap();
    assert_eq!(listed["invitations"][0]["issued_by"], json!(issuer));

    // An invitation token sets the password of the account it creates.
    exec(&world, "DELETE FROM users WHERE user_id=?", &[&cast.root.user_id]).await;
    let (status, response) = world
        .bearer(&cast.admin, Method::POST, "/api/v1/admin/account-invitations", Some(json!({"username": "Admin@Example.Test"})))
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{response}");
    assert_eq!(error_code(&response), "INSTANCE_ROLE_PROTECTED");
    assert!(response.get("token").is_none());
}

#[tokio::test]
async fn destructive_routes_ask_a_stored_admin_for_the_password() {
    let world = world().await;
    let cast = cast(&world).await;
    for name in ["disable", "revoke-all", "take-over", "remove-member"] {
        let strip = |body: Option<Value>| {
            let mut body = body.unwrap();
            body.as_object_mut().unwrap().remove("login_verifier");
            body
        };
        let (method, path, body) = request(&world, &cast, name).await;
        let before = state_of_world(&world).await;
        let (status, response) = world.bearer(&cast.admin, method.clone(), &path, Some(strip(body.clone()))).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{name}: {response}");
        assert_eq!(error_code(&response), "REAUTH_REQUIRED", "{name}");
        for actor in [&cast.admin, &cast.root] {
            let mut wrong = body.clone().unwrap();
            wrong["login_verifier"] = json!(wrong_password());
            let (status, response) = world.bearer(actor, method.clone(), &path, Some(wrong)).await;
            assert_eq!(status, StatusCode::UNAUTHORIZED, "{name}: {response}");
            assert_eq!(error_code(&response), "REAUTH_REQUIRED", "{name}");
        }
        assert_eq!(state_of_world(&world).await, before, "{name}");
        // Older clients send no password.
        let (status, response) = world.bearer(&cast.root, method, &path, Some(strip(body))).await;
        assert_eq!(status, StatusCode::OK, "{name}: {response}");
    }
    // No body at all, as before.
    let (method, path, _) = request(&world, &cast, "revoke-all").await;
    let (status, response) = world.bearer(&cast.root, method, &path, None).await;
    assert_eq!(status, StatusCode::OK, "{response}");
}

#[tokio::test]
async fn member_removal_keeps_the_last_owner_and_owned_vaults() {
    let world = world().await;
    let cast = cast(&world).await;
    let owner = account(&world, "owner@example.test").await;
    let leaver = account(&world, "leaver@example.test").await;
    let outsider = account(&world, "outsider@example.test").await;
    let org = organization(&world, &owner, &[(&leaver, "member"), (&cast.member, "member")]).await;
    let vault = world.vault(&leaver, &[(&cast.member, "viewer")]).await;
    attach(&world, &org, &vault, &leaver).await;

    let admin_path = |user: &str| format!("/api/v1/admin/organizations/{org}/members/{user}");
    let org_path = |user: &str| format!("/api/v1/orgs/{org}/members/{user}");
    let before = state_of_world(&world).await;
    for body in [json!({"detach_vaults": false, "login_verifier": password()}), json!({"login_verifier": password()})] {
        let (status, response) = world.bearer(&cast.admin, Method::DELETE, &admin_path(&leaver.user_id), Some(body)).await;
        assert_eq!(status, StatusCode::CONFLICT, "{response}");
        assert_eq!(error_code(&response), "MEMBER_OWNS_VAULTS");
    }
    let (status, response) = world
        .bearer(&owner, Method::DELETE, &format!("{}?detach_vaults=false", org_path(&leaver.user_id)), None)
        .await;
    assert_eq!(status, StatusCode::CONFLICT, "{response}");
    assert_eq!(error_code(&response), "MEMBER_OWNS_VAULTS");
    for path in [admin_path(&owner.user_id), org_path(&owner.user_id)] {
        let actor = if path.contains("/admin/") { &cast.root } else { &owner };
        let body = path.contains("/admin/").then(|| json!({"detach_vaults": true}));
        let (status, response) = world.bearer(actor, Method::DELETE, &path, body).await;
        assert_eq!(status, StatusCode::CONFLICT, "{response}");
        assert_eq!(error_code(&response), "ORG_LAST_OWNER");
    }
    for user in [&outsider.user_id, &Uuid::new_v4().to_string()] {
        let (status, _) = world
            .bearer(&cast.root, Method::DELETE, &admin_path(user), Some(json!({"detach_vaults": true})))
            .await;
        assert_eq!(status, StatusCode::NOT_FOUND);
    }
    assert_eq!(state_of_world(&world).await, before);

    let (status, response) = world
        .bearer(&cast.admin, Method::DELETE, &admin_path(&leaver.user_id), Some(json!({"detach_vaults": true, "login_verifier": password()})))
        .await;
    assert_eq!(status, StatusCode::OK, "{response}");
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_vault_orgs WHERE vault_id=?", &vault).await, 0);
    let (_, log) = world.bearer(&owner, Method::GET, &format!("/api/v1/orgs/{org}/audit"), None).await;
    assert!(log.to_string().contains("org.member_removed"), "{log}");

    // Without the query the organization's own removal behaves as before.
    let second = world.vault(&cast.member, &[]).await;
    attach(&world, &org, &second, &cast.member).await;
    let (status, response) = world.bearer(&owner, Method::DELETE, &org_path(&cast.member.user_id), None).await;
    assert_eq!(status, StatusCode::OK, "{response}");
}

#[tokio::test]
async fn offboarding_and_todo_follow_the_server_state() {
    let world = world().await;
    let cast = cast(&world).await;
    let owner = account(&world, "owner@example.test").await;
    let leaver = account(&world, "leaver@example.test").await;
    let waiting = account(&world, "waiting@example.test").await;
    let outsider = account(&world, "outsider@example.test").await;
    let org = organization(&world, &owner, &[(&leaver, "owner"), (&cast.member, "member"), (&waiting, "member")]).await;
    let other_org = organization(&world, &leaver, &[]).await;
    // The leaver's own Vault, and one of the owner's they were granted.
    let owned = world.vault(&leaver, &[(&cast.member, "viewer")]).await;
    attach(&world, &org, &owned, &leaver).await;
    let shared = world.vault(&owner, &[(&leaver, "editor")]).await;
    attach(&world, &org, &shared, &owner).await;
    exec(&world, "INSERT INTO cloud_vault_member_sources(vault_id,user_id,created_epoch) VALUES(?,?,1)", &[&shared, &leaver.user_id]).await;
    let by_hand = world.vault(&outsider, &[(&leaver, "viewer")]).await;
    exec(&world, "INSERT INTO cloud_vault_grants(vault_id,org_id,principal_type,principal_id,role,granted_by,created_at,updated_at) VALUES(?,?,'user',?,'editor',?,'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')", &[&shared, &org, &leaver.user_id, &owner.user_id]).await;
    exec(&world, "INSERT INTO cloud_vault_grants(vault_id,org_id,principal_type,principal_id,role,granted_by,created_at,updated_at) VALUES(?,?,'user',?,'viewer',?,'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')", &[&shared, &org, &waiting.user_id, &owner.user_id]).await;
    exec(&world, "INSERT INTO cloud_device_cards(device_id,user_id,card_json,published_at) VALUES(?,?,'{}','2026-01-01T00:00:00Z')", &[&waiting.device_id, &waiting.user_id]).await;

    let admin_view = format!("/api/v1/admin/accounts/{}/offboarding", leaver.user_id);
    let org_view = format!("/api/v1/orgs/{org}/members/{}/offboarding", leaver.user_id);
    let todo = format!("/api/v1/orgs/{org}/todo");

    let (status, view) = world.bearer(&cast.auditor, Method::GET, &admin_view, None).await;
    assert_eq!(status, StatusCode::OK, "{view}");
    assert_eq!(view["account"]["username"], "leaver@example.test");
    assert_eq!(view["account"]["active_sessions"], 1);
    assert_eq!(view["account"]["active_devices"], 1);
    assert_eq!(view["organizations"].as_array().unwrap().len(), 2);
    let sole: Vec<(&str, bool)> = view["organizations"]
        .as_array()
        .unwrap()
        .iter()
        .map(|o| (o["org_id"].as_str().unwrap(), o["sole_active_owner"].as_bool().unwrap()))
        .collect();
    assert!(sole.contains(&(org.as_str(), false)) && sole.contains(&(other_org.as_str(), true)), "{view}");
    assert_eq!(view["owned_team_vaults"][0]["vault_id"], owned.as_str());
    assert_eq!(view["owned_team_vaults"][0]["other_key_holders"], 1);
    assert_eq!(view["rotations"], json!([]));
    // Only what was shared by hand: not the grant, not their own Vaults.
    assert_eq!(view["direct_vaults"], json!([{"vault_id": by_hand, "owner_username": "outsider@example.test", "role": "viewer"}]));

    let (status, view) = world.bearer(&owner, Method::GET, &org_view, None).await;
    assert_eq!(status, StatusCode::OK, "{view}");
    assert!(view.get("account").is_none());
    assert!(view.get("direct_vaults").is_none(), "an organization does not see other Vaults: {view}");
    assert_eq!(view["organizations"].as_array().unwrap().len(), 1);
    assert_eq!(view["owned_team_vaults"].as_array().unwrap().len(), 1);

    let (status, work) = world.bearer(&owner, Method::GET, &todo, None).await;
    assert_eq!(status, StatusCode::OK, "{work}");
    assert_eq!(work["waiting_for_owner"], json!([{"vault_id": shared, "owner_username": "owner@example.test", "usernames": ["waiting@example.test"]}]));
    assert_eq!(work["single_key_holder"], json!([]));
    assert_eq!(work["inactive_owner"], json!([]));
    assert_eq!(work["rotations"], json!([]));

    for path in [&org_view, &todo] {
        let (status, body) = world.bearer(&cast.member, Method::GET, path, None).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
        assert_eq!(error_code(&body), "ORG_ROLE_REQUIRED");
        for actor in [&outsider, &cast.root] {
            let (status, _) = world.bearer(actor, Method::GET, path, None).await;
            assert_eq!(status, StatusCode::NOT_FOUND);
        }
        let (status, _) = world.bearer(&cast.disabled, Method::GET, path, None).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
    }

    let (status, body) = world
        .bearer(&cast.root, Method::PUT, &format!("/api/v1/admin/accounts/{}/status", leaver.user_id), Some(json!({"status": "disabled"})))
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (_, work) = world.bearer(&owner, Method::GET, &todo, None).await;
    assert_eq!(work["inactive_owner"], json!([{"vault_id": owned, "owner_username": "leaver@example.test", "managers": []}]), "{work}");
    // A disabled account is not a usable second key holder.
    assert_eq!(work["single_key_holder"].as_array().unwrap().len(), 2, "{work}");

    let (status, body) = world.bearer(&owner, Method::DELETE, &format!("/api/v1/orgs/{org}/members/{}", leaver.user_id), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (_, work) = world.bearer(&owner, Method::GET, &todo, None).await;
    assert_eq!(work["rotations"], json!([{"vault_id": shared, "owner_username": "owner@example.test", "usernames": ["leaver@example.test"]}]), "{work}");
    for (actor, path, org_id) in [(&owner, &org_view, &org), (&cast.root, &admin_view, &org)] {
        let (_, view) = world.bearer(actor, Method::GET, path, None).await;
        assert_eq!(view["rotations"], json!([{"vault_id": shared, "org_id": org_id, "owner_username": "owner@example.test", "state": "pending"}]), "{view}");
        assert_eq!(view["owned_team_vaults"], json!([]));
        let text = view.to_string();
        for secret in ["envelope", "token", "public_key", "vault_name", "card"] {
            assert!(!text.contains(secret), "{text}");
        }
    }
    let stranger = format!("/api/v1/orgs/{org}/members/{}/offboarding", outsider.user_id);
    let (_, view) = world.bearer(&owner, Method::GET, &stranger, None).await;
    assert_eq!(view, json!({"organizations": [], "owned_team_vaults": [], "rotations": []}));
}

#[tokio::test]
async fn disabling_an_account_ends_its_command_line_and_live_access() {
    let world = world().await;
    let cast = cast(&world).await;
    let target = account(&world, "cli@example.test").await;
    let t = &target.user_id;
    for (login, token) in [("signed-in", Some("hash")), ("approved-not-collected", None)] {
        exec(
            &world,
            "INSERT INTO cli_device_logins(login_id,generation,device_name,requested_at,expires_at,next_poll_at,user_id,token_hash) VALUES(?,'g','cli',1,99999999999,1,?,?)",
            &[login, t, token.unwrap_or("")],
        )
        .await;
    }
    exec(&world, "UPDATE cli_device_logins SET token_hash=NULL WHERE token_hash=''", &[]).await;
    let (status, _) = world.bearer(&target, Method::GET, "/api/v1/me", None).await;
    assert_eq!(status, StatusCode::OK);
    let (status, body) = world
        .bearer(&cast.admin, Method::PUT, &format!("/api/v1/admin/accounts/{t}/status"), Some(json!({"status": "disabled", "login_verifier": password()})))
        .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cli_device_logins WHERE user_id=?", t).await, 0);
    assert_eq!(count(&world, "SELECT COUNT(*) FROM sessions WHERE user_id=? AND revoked_at IS NULL", t).await, 0);
    let (status, _) = world.bearer(&target, Method::GET, "/api/v1/me", None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn restricted_organization_creation_is_for_root_and_admins() {
    let world = World::with(|config| config.org_creation_any = false).await;
    let cast = cast(&world).await;
    for (who, actor, expected) in [
        ("root", &cast.root, StatusCode::CREATED),
        ("admin", &cast.admin, StatusCode::CREATED),
        ("admin without two-step", &cast.unprotected, StatusCode::FORBIDDEN),
        ("auditor", &cast.auditor, StatusCode::FORBIDDEN),
        ("member", &cast.member, StatusCode::FORBIDDEN),
        ("disabled", &cast.disabled, StatusCode::UNAUTHORIZED),
    ] {
        let (status, body) = world
            .bearer(actor, Method::POST, "/api/v1/orgs", Some(json!({"name": format!("Org of {who}")})))
            .await;
        assert_eq!(status, expected, "{who}: {body}");
    }
}

#[tokio::test]
async fn entering_the_password_again_never_uses_up_sign_in_attempts() {
    let mut world = world().await;
    let cast = cast(&world).await;
    let limits = &mut Arc::make_mut(&mut world.state.config).auth_rate_limits;
    limits.login_user_limit = 2;
    limits.login_pair_limit = 2;
    let target = account(&world, "target@example.test").await;
    let status_path = format!("/api/v1/admin/accounts/{}/status", target.user_id);
    let attempt = json!({"status": "disabled", "login_verifier": wrong_password()});
    // Four times the sign-in limit, then closed, whatever is sent.
    for _ in 0..8 {
        let (status, body) = world.bearer(&cast.admin, Method::PUT, &status_path, Some(attempt.clone())).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    }
    for verifier in [wrong_password(), password()] {
        let (status, body) = world
            .bearer(&cast.admin, Method::PUT, &status_path, Some(json!({"status": "disabled", "login_verifier": verifier})))
            .await;
        assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "{body}");
    }
    let sign_in = count(&world, "SELECT COUNT(*) FROM auth_rate_limits WHERE endpoint=?", "login").await;
    assert_eq!(sign_in, 0);
    assert_eq!(count(&world, "SELECT COUNT(*) FROM users WHERE status='active' AND user_id=?", &target.user_id).await, 1);
}

#[tokio::test]
async fn admin_can_invite_without_joining_the_organization() {
    let world = world().await;
    let cast = cast(&world).await;
    let invited = account(&world, "invited@example.test").await;
    let org = organization(&world, &cast.root, &[]).await;
    let path = format!("/api/v1/admin/organizations/{org}/invitations");
    let request = json!({"role": "member", "intended_username": "invited@example.test"});
    for actor in [&cast.auditor, &cast.member] {
        let (status, _) = world.bearer(actor, Method::POST, &path, Some(request.clone())).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    let (status, response) = world.bearer(&cast.admin, Method::POST, &path, Some(request.clone())).await;
    assert_eq!((status, error_code(&response)), (StatusCode::UNAUTHORIZED, "REAUTH_REQUIRED"));
    let mut verified = request.clone();
    verified["login_verifier"] = json!(password());
    let (status, created) = world.bearer(&cast.admin, Method::POST, &path, Some(verified)).await;
    assert_eq!(status, StatusCode::CREATED, "{created}");
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_org_members WHERE org_id=?", &org).await, 1);
    let token = created["token"].as_str().unwrap();
    let (status, _) = world.bearer(&cast.member, Method::POST, "/api/v1/org-invitations/accept", Some(json!({"token": token}))).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    let (status, accepted) = world.bearer(&invited, Method::POST, "/api/v1/org-invitations/accept", Some(json!({"token": token}))).await;
    assert_eq!(status, StatusCode::OK, "{accepted}");
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_org_members WHERE org_id=?", &org).await, 2);
    assert_eq!(count(&world, "SELECT COUNT(*) FROM audit_events WHERE action=?", "instance.organization_invitation_created").await, 1);
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_audit_events WHERE scope_id=? AND action='org.invitation_created'", &org).await, 1);
    let missing = format!("/api/v1/admin/organizations/{}/invitations", Uuid::new_v4());
    assert_eq!(world.bearer(&cast.root, Method::POST, &missing, Some(request)).await.0, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn admin_membership_adds_are_atomic_additive_and_audited() {
    let world = world().await;
    let cast = cast(&world).await;
    let org = organization(&world, &cast.root, &[]).await;
    let other = organization(&world, &cast.member, &[]).await;
    let team = |i: u8| Uuid::from_bytes([i; 16]).to_string();
    for i in 1..=4 {
        exec(
            &world,
            "INSERT INTO cloud_teams(org_id,team_id,name,name_key,created_at) VALUES(?,?,?,?,'2026-01-01T00:00:00Z')",
            &[if i == 4 { &other } else { &org }, &team(i), &team(i), &team(i)],
        )
        .await;
    }
    let base = format!("/api/v1/admin/organizations/{org}");
    let path = |who: &Account| format!("{base}/members/{}", who.user_id);
    let request = json!({"team_ids": [team(1), team(2)]});
    for actor in [&cast.auditor, &cast.member] {
        let (status, _) = world.bearer(actor, Method::PUT, &path(&cast.member), Some(request.clone())).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    let (status, response) = world.bearer(&cast.admin, Method::PUT, &path(&cast.member), Some(request.clone())).await;
    assert_eq!((status, error_code(&response)), (StatusCode::UNAUTHORIZED, "REAUTH_REQUIRED"));
    for (target, ids, expected) in [
        (&cast.disabled, vec![], StatusCode::NOT_FOUND),
        (&cast.member, vec![team(1), team(4)], StatusCode::NOT_FOUND),
        (&cast.member, vec![team(1), team(1)], StatusCode::UNPROCESSABLE_ENTITY),
    ] {
        let (status, _) = world.bearer(&cast.root, Method::PUT, &path(target), Some(json!({"team_ids": ids}))).await;
        assert_eq!(status, expected);
    }
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_org_members WHERE org_id=?", &org).await, 1);
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_team_members WHERE org_id=?", &org).await, 0);
    let mut verified = request.clone();
    verified["login_verifier"] = json!(password());
    let (status, added) = world.bearer(&cast.admin, Method::PUT, &path(&cast.member), Some(verified)).await;
    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(added["role"], "member");
    assert_eq!(added["added_team_ids"], request["team_ids"]);
    let (_, again) = world.bearer(&cast.root, Method::PUT, &path(&cast.member), Some(request)).await;
    assert_eq!(again["added_team_ids"], json!([]));
    let extra = json!({"team_ids": [team(2), team(3)]});
    let (_, more) = world.bearer(&cast.root, Method::PUT, &path(&cast.member), Some(extra)).await;
    assert_eq!(more["added_team_ids"], json!([team(3)]));
    assert_eq!(count(&world, "SELECT revision FROM cloud_teams WHERE team_id=?", &team(2)).await, 2);
    let (_, detail) = world.bearer(&cast.root, Method::GET, &base, None).await;
    assert_eq!(detail["member_count"], 2);
    assert_eq!(detail["members"][1]["team_ids"], json!([team(1), team(2), team(3)]));
    assert_eq!(count(&world, "SELECT COUNT(*) FROM audit_events WHERE action=?", "instance.organization_membership_added").await, 2);
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_audit_events WHERE scope_id=? AND action='org.membership_added'", &org).await, 2);
    let (_, owner) = world.bearer(&cast.root, Method::PUT, &path(&cast.root), Some(json!({"team_ids": [team(1)]}))).await;
    assert_eq!(owner["role"], "owner");
    let (_, member) = world.bearer(&cast.root, Method::PUT, &path(&cast.auditor), Some(json!({"team_ids": []}))).await;
    assert_eq!(member["role"], "member");
    assert_eq!(count(&world, "SELECT COUNT(*) FROM cloud_org_members WHERE user_id=?", &cast.member.user_id).await, 2);
}

#[tokio::test]
async fn organization_roles_are_local_and_new_members_default_to_viewer() {
    let w = world().await;
    let cast = cast(&w).await;
    let org = organization(&w, &cast.root, &[]).await;
    let other = organization(&w, &cast.root, &[]).await;
    let vault = w.vault(&cast.root, &[]).await;
    let url = format!("/api/v1/vaults/{vault}");
    let (status, _) = w.bearer(&cast.root, Method::PUT, &format!("{url}/organization"), Some(json!({"org_id": org}))).await;
    assert_eq!(status, StatusCode::OK);
    let path = format!("/api/v1/admin/organizations/{org}/members/{}", cast.member.user_id);
    let (_, body) = w.bearer(&cast.root, Method::PUT, &path, Some(json!({"team_ids":[]}))).await;
    assert_eq!(body["role"], "member");
    let grants = |role: &str| format!("SELECT COUNT(*) FROM cloud_vault_grants WHERE principal_id=? AND role='{role}'");
    assert_eq!(count(&w, &grants("viewer"), &cast.member.user_id).await, 1);
    let (_, body) = w.bearer(&cast.root, Method::PUT, &path, Some(json!({"team_ids":[], "role":"editor","expected_role":"member"}))).await;
    assert_eq!(body["role"], "editor");
    assert_eq!(count(&w, &grants("editor"), &cast.member.user_id).await, 1);
    let teams = format!("/api/v1/orgs/{org}/teams");
    let create = Some(json!({"name":"Ops"}));
    assert_eq!(w.bearer(&cast.member, Method::POST, &teams, create.clone()).await.0, StatusCode::FORBIDDEN);
    let role_path = format!("/api/v1/orgs/{org}/members/{}",cast.member.user_id);
    assert_eq!(w.bearer(&cast.root, Method::PUT, &role_path, Some(json!({"role":"admin"}))).await.0, StatusCode::OK);
    assert_eq!(w.bearer(&cast.member, Method::POST, &teams, create.clone()).await.0, StatusCode::CREATED);
    assert_eq!(w.bearer(&cast.member, Method::POST, &format!("/api/v1/orgs/{other}/teams"), create).await.0, StatusCode::NOT_FOUND);
    assert_eq!(w.bearer(&cast.member, Method::GET, "/api/v1/admin/roles", None).await.0, StatusCode::FORBIDDEN);
    assert_eq!(w.bearer(&cast.root, Method::PUT, &path, Some(json!({"team_ids":[], "role":"viewer","expected_role":"member"}))).await.0, StatusCode::CONFLICT);
    let (_, invite) = w.bearer(&cast.member, Method::POST, &format!("/api/v1/orgs/{org}/invitations"), Some(json!({"role":"editor"}))).await;
    let invited = account(&w,"role-test@example.test").await;
    let (_, joined) = w.bearer(&invited, Method::POST, "/api/v1/org-invitations/accept", Some(json!({"token":invite["token"]}))).await;
    assert_eq!(joined["role"], "editor");
    assert_eq!(count(&w, &grants("editor"), &invited.user_id).await, 1);
    assert_eq!(count(&w, "SELECT COUNT(*) FROM vault_members WHERE vault_id=?", &vault).await, 1);
}

#[path = "password_reset_tests.rs"]
mod password_reset;
