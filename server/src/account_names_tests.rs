use axum::http::{HeaderMap, Method, StatusCode};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use serde_json::{Value, json};
use std::sync::Arc;

use super::{AccountNames, is_plain_username};
use crate::{
    cloud_tests::{Account, World},
    credential_visibility_tests::registration_body,
};

const INVITATIONS: &str = "/api/v1/admin/account-invitations";

async fn world() -> (World, Account) {
    let mut world = World::new().await;
    let limits = &mut Arc::make_mut(&mut world.state.config).auth_rate_limits;
    limits.login_user_limit = 1_000;
    limits.login_pair_limit = 1_000;
    limits.login_ip_limit = 1_000;
    sqlx::query("UPDATE instance_meta SET setup_consumed_at='2026-01-01T00:00:00Z' WHERE id=1")
        .execute(&world.state.db)
        .await
        .unwrap();
    let root = world.account("admin@example.test").await;
    (world, root)
}

async fn public(world: &World, path: &str, body: Value) -> (StatusCode, Value) {
    let (status, _, value) = world
        .call(Method::POST, path, HeaderMap::new(), Some(body))
        .await;
    (status, value)
}

async fn invite(world: &World, by: &Account, body: Value) -> (StatusCode, Value) {
    world
        .bearer(by, Method::POST, INVITATIONS, Some(body))
        .await
}

fn token(invited: &Value) -> String {
    invited["invitation"]["token"].as_str().unwrap().to_owned()
}

fn code(body: &Value) -> &str {
    body["error"]["code"]
        .as_str()
        .or_else(|| body["code"].as_str())
        .unwrap_or("")
}

async fn rename(
    world: &World,
    by: &Account,
    user_id: &str,
    username: &str,
    email: Option<&str>,
) -> (StatusCode, Value) {
    world
        .bearer(
            by,
            Method::PUT,
            &format!("/api/v1/admin/accounts/{user_id}/names"),
            Some(json!({"username": username, "email": email})),
        )
        .await
}

#[test]
fn plain_usernames() {
    for good in [
        "farmeryang",
        "a1",
        "first.last",
        "ops-team_2",
        &"a".repeat(64),
    ] {
        assert!(is_plain_username(good), "{good}");
    }
    for bad in [
        "",
        "a",
        ".dot",
        "dot.",
        "-x",
        "x_",
        "two words",
        "名字",
        "a@b",
        "a/b",
        &"a".repeat(65),
    ] {
        assert!(!is_plain_username(bad), "{bad}");
    }
}

#[test]
fn a_username_that_is_an_email_is_the_email() {
    let both = |username: &str, email: Option<&str>| AccountNames::new(username, email);
    assert_eq!(
        both(" Me@Example.TEST ", None).unwrap().email.as_deref(),
        Some("me@example.test")
    );
    assert_eq!(
        both("me", Some(" Me@Example.TEST"))
            .unwrap()
            .email
            .as_deref(),
        Some("me@example.test")
    );
    assert_eq!(both("me", Some("  ")).unwrap().email, None);
    assert_eq!(
        both("me@example.test", Some("other@example.test"))
            .unwrap_err()
            .body
            .code,
        "INVALID_USERNAME"
    );
    for bad in ["me", "@x", "x@", "a@b@c", "a b@c"] {
        assert_eq!(
            both("me", Some(bad)).unwrap_err().body.code,
            "INVALID_EMAIL",
            "{bad}"
        );
    }
}

#[tokio::test]
async fn an_invited_account_signs_in_with_either_name() {
    let (world, root) = world().await;
    let (status, invited) = invite(
        &world,
        &root,
        json!({"username": "FarmerYang", "email": "Farmer@Example.test"}),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED, "{invited}");
    assert_eq!(invited["invitation"]["username"], "farmeryang");
    assert_eq!(invited["invitation"]["email"], "farmer@example.test");

    // The person may type either name when they register; a third one fails.
    let (stranger, _) =
        registration_body("someone", ("instance_invitation_token", &token(&invited)));
    assert_eq!(
        public(&world, "/api/v1/auth/register", stranger).await.0,
        StatusCode::UNAUTHORIZED
    );
    let (body, _) = registration_body(
        "farmer@example.test",
        ("instance_invitation_token", &token(&invited)),
    );
    let (status, session) = public(&world, "/api/v1/auth/register", body.clone()).await;
    assert_eq!(status, StatusCode::OK, "{session}");

    let mut salts = Vec::new();
    for name in ["farmeryang", " Farmer@Example.TEST "] {
        let (status, prelogin) =
            public(&world, "/api/v1/auth/prelogin", json!({"username": name})).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(prelogin["account_id"], body["account_id"], "{name}");
        salts.push(prelogin["kdf"]["salt"].clone());
        let (status, signed_in) = public(
            &world,
            "/api/v1/auth/login",
            json!({"username": name, "login_verifier": body["login_verifier"], "device_id": body["device"]["device_id"]}),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{name}: {signed_in}");
    }
    assert_eq!(salts[0], salts[1]);

    let mut headers = HeaderMap::new();
    let bearer = format!("Bearer {}", session["access_token"].as_str().unwrap());
    headers.insert("authorization", bearer.parse().unwrap());
    let (_, _, me) = world.call(Method::GET, "/api/v1/me", headers, None).await;
    assert_eq!(
        (&me["username"], &me["email"]),
        (&json!("farmeryang"), &json!("farmer@example.test"))
    );
}

#[tokio::test]
async fn older_clients_see_the_answers_they_know() {
    let (world, root) = world().await;
    let (status, invited) = invite(&world, &root, json!({"username": "old@example.test"})).await;
    assert_eq!(status, StatusCode::CREATED);
    assert!(invited["invitation"].get("email").is_none());
    for path in [INVITATIONS, "/api/v1/admin/accounts"] {
        let list = if path == INVITATIONS {
            "invitations"
        } else {
            "accounts"
        };
        let (_, plain) = world.bearer(&root, Method::GET, path, None).await;
        assert!(plain[list][0].get("email").is_none(), "{path}");
        let (_, asked) = world
            .bearer(&root, Method::GET, &format!("{path}?with_email=true"), None)
            .await;
        assert!(asked[list][0].get("email").is_some(), "{path}");
    }
    let (_, asked) = world
        .bearer(
            &root,
            Method::GET,
            &format!("{INVITATIONS}?with_email=true"),
            None,
        )
        .await;
    assert_eq!(asked["invitations"][0]["email"], "old@example.test");
}

#[tokio::test]
async fn one_name_never_leads_to_two_accounts() {
    let (world, root) = world().await;
    let first = world.account("first").await;
    let second = world.account("second").await;
    assert_eq!(
        rename(
            &world,
            &root,
            &first.user_id,
            "first",
            Some("shared@example.test")
        )
        .await
        .0,
        StatusCode::OK
    );

    let (status, body) = rename(
        &world,
        &root,
        &second.user_id,
        "second",
        Some("shared@example.test"),
    )
    .await;
    assert_eq!((status, code(&body)), (StatusCode::CONFLICT, "EMAIL_TAKEN"));
    let (status, body) = rename(&world, &root, &second.user_id, "first", None).await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::CONFLICT, "USERNAME_TAKEN")
    );
    let (status, body) = rename(&world, &root, &second.user_id, "shared@example.test", None).await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::CONFLICT, "USERNAME_TAKEN")
    );
    for invitation in [
        json!({"username": "first"}),
        json!({"username": "third", "email": "shared@example.test"}),
    ] {
        assert_eq!(
            invite(&world, &root, invitation).await.0,
            StatusCode::CONFLICT
        );
    }
    // The database refuses it as well, across the two columns.
    for sql in [
        "UPDATE users SET email='first' WHERE username='second'",
        "UPDATE users SET username='shared@example.test' WHERE username='second'",
        "INSERT INTO users(user_id,username,created_at) VALUES('x','shared@example.test','now')",
        "INSERT INTO users(user_id,username,email,created_at) VALUES('x','third','first','now')",
    ] {
        assert!(
            sqlx::query(sql).execute(&world.state.db).await.is_err(),
            "{sql}"
        );
    }
}

#[tokio::test]
async fn a_newer_invitation_replaces_every_pending_one_it_shares_a_name_with() {
    let (world, root) = world().await;
    let (_, old) = invite(
        &world,
        &root,
        json!({"username": "a-name", "email": "one@example.test"}),
    )
    .await;
    let (_, other) = invite(
        &world,
        &root,
        json!({"username": "unrelated", "email": null}),
    )
    .await;
    let (_, new) = invite(
        &world,
        &root,
        json!({"username": "b-name", "email": "one@example.test"}),
    )
    .await;
    let mut statuses = Vec::new();
    let (_, listed) = world.bearer(&root, Method::GET, INVITATIONS, None).await;
    for invited in [&old, &other, &new] {
        let id = &invited["invitation"]["invitation_id"];
        let row = listed["invitations"]
            .as_array()
            .unwrap()
            .iter()
            .find(|row| &row["invitation_id"] == id)
            .unwrap();
        statuses.push(row["status"].as_str().unwrap().to_owned());
    }
    assert_eq!(statuses, ["revoked", "pending", "pending"]);
}

#[tokio::test]
async fn names_never_hand_out_or_drop_the_root_role() {
    let (mut world, root) = world().await;
    Arc::make_mut(&mut world.state.config).admin_usernames = vec![
        "admin@example.test".into(),
        "boss".into(),
        "chief@example.test".into(),
    ];
    let admin = world.account("helper").await;
    let member = world.account("member").await;
    for sql in [
        "INSERT INTO instance_roles(user_id,role,granted_at) VALUES(?,'admin','2026-01-01T00:00:00Z')",
        "INSERT INTO auth_mfa(user_id,totp_seed_envelope,enabled_at,last_totp_step) VALUES(?,'seed',1,1)",
    ] {
        sqlx::query(sql)
            .bind(&admin.user_id)
            .execute(&world.state.db)
            .await
            .unwrap();
    }
    let verifier = URL_SAFE_NO_PAD.encode([0x37_u8; 32]);
    let (hash, salt) = crate::auth::password_hash(&verifier).unwrap();
    sqlx::query("INSERT INTO auth_credentials(user_id,login_verifier_hash,verifier_salt,kdf_json,account_key_envelope) VALUES(?,?,?,'{}','{}')")
        .bind(&admin.user_id)
        .bind(hash)
        .bind(salt)
        .execute(&world.state.db)
        .await
        .unwrap();
    let as_admin = async |user_id: &str, username: &str, email: Option<&str>| {
        world
            .bearer(
                &admin,
                Method::PUT,
                &format!("/api/v1/admin/accounts/{user_id}/names"),
                Some(json!({"username": username, "email": email, "login_verifier": verifier})),
            )
            .await
    };
    for (user_id, username, email) in [
        (&member.user_id, "boss", None),
        (&member.user_id, "member", Some("chief@example.test")),
        (&root.user_id, "admin@example.test", None),
        (&admin.user_id, "helper2", None),
    ] {
        let (status, body) = as_admin(user_id, username, email).await;
        assert_eq!(
            (status, code(&body)),
            (StatusCode::FORBIDDEN, "INSTANCE_ROLE_PROTECTED"),
            "{username} {email:?}"
        );
    }
    let (status, body) = as_admin(&member.user_id, "member", Some("m@example.test")).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    // A pending root invitation cannot be replaced through its email either.
    assert_eq!(
        invite(
            &world,
            &root,
            json!({"username": "boss", "email": "b@example.test"})
        )
        .await
        .0,
        StatusCode::CREATED
    );
    let (status, body) = invite(
        &world,
        &admin,
        json!({"username": "other", "email": "b@example.test"}),
    )
    .await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::FORBIDDEN, "INSTANCE_ROLE_PROTECTED")
    );

    // Root keeps a configured name, and may move to another configured one.
    let (status, body) = rename(&world, &root, &root.user_id, "plain", None).await;
    assert_eq!(
        (status, code(&body)),
        (StatusCode::CONFLICT, "ROOT_USERNAME_FIXED")
    );
    assert_eq!(
        rename(
            &world,
            &root,
            &root.user_id,
            "admin@example.test",
            Some("me@example.test")
        )
        .await
        .0,
        StatusCode::OK
    );
    let (status, body) = rename(&world, &root, &root.user_id, "chief@example.test", None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[tokio::test]
async fn the_migration_makes_existing_names_the_email() {
    use sqlx::{Connection, Row};
    let mut db = sqlx::SqliteConnection::connect("sqlite::memory:")
        .await
        .unwrap();
    for sql in [
        "CREATE TABLE users(user_id TEXT PRIMARY KEY,username TEXT NOT NULL UNIQUE)",
        "CREATE TABLE account_invitations(invitation_id TEXT PRIMARY KEY,username TEXT NOT NULL)",
        "INSERT INTO users VALUES('1','one@example.test'),('2','two@example.test')",
        "INSERT INTO account_invitations VALUES('i','three@example.test')",
        include_str!("../migrations/0067_account_email.sql"),
        "UPDATE users SET username='two' WHERE user_id='2'",
    ] {
        sqlx::raw_sql(sql).execute(&mut db).await.unwrap();
    }
    let rows = sqlx::query("SELECT username,email FROM users ORDER BY user_id")
        .fetch_all(&mut db)
        .await
        .unwrap();
    let names: Vec<(String, String)> = rows.iter().map(|row| (row.get(0), row.get(1))).collect();
    assert_eq!(
        names[0],
        ("one@example.test".into(), "one@example.test".into())
    );
    assert_eq!(names[1], ("two".into(), "two@example.test".into()));
}
