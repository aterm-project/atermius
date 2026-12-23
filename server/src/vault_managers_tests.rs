//! Vault managers through the real router: appointment, what a manager may and
//! may not do, succession, and the signed-manifest rules.
use axum::http::{HeaderMap, Method, StatusCode};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use ed25519_dalek::{Signer, SigningKey};
use serde_json::{Value, json};
use sha2::Digest;
use uuid::Uuid;

use crate::cloud_tests::{Account, World};
use crate::vault_managers::{validate_manager_step, validate_succession_step};

fn sign(key: &SigningKey, payload: &Value) -> String {
    URL_SAFE_NO_PAD.encode(key.sign(&crate::jcs(payload).unwrap()).to_bytes())
}

fn fingerprint() -> String {
    URL_SAFE_NO_PAD.encode(sha2::Sha256::digest([5_u8; 32]))
}

fn name_envelope() -> Value {
    json!({"version":1,"nonce":URL_SAFE_NO_PAD.encode([1_u8; 24]),"ciphertext":URL_SAFE_NO_PAD.encode([2_u8; 32])})
}

fn entry(account: &Account, role: &str) -> Value {
    json!({"user_id":account.user_id,"role":role,"state":"active","encryption_key_fingerprint":fingerprint()})
}

struct Team {
    world: World,
    vault: String,
    owner: Account,
    manager: Account,
    second: Account,
    editor: Account,
    viewer: Account,
}

struct Head {
    version: i64,
    epoch: i64,
    digest: String,
    body: Value,
}

async fn exec(world: &World, sql: &'static str, binds: &[&str]) {
    let mut query = sqlx::query(sql);
    for value in binds {
        query = query.bind(value.to_string());
    }
    query.execute(&world.state.db).await.unwrap();
}

async fn number(world: &World, sql: &'static str, binds: &[&str]) -> i64 {
    let mut query = sqlx::query_scalar(sql);
    for value in binds {
        query = query.bind(value.to_string());
    }
    query.fetch_one(&world.state.db).await.unwrap()
}

/// A Vault with a signed first manifest, as the owner's client creates it.
async fn signed_vault(world: &World, owner: &Account, members: &[(&Account, &str)]) -> String {
    let vault = world.vault(owner, members).await;
    let list: Vec<Value> = std::iter::once((owner, "owner"))
        .chain(members.iter().copied())
        .map(|(account, role)| entry(account, role))
        .collect();
    let body = json!({"key_epoch":1,"display_name_envelope":name_envelope(),"members":list,"signer_device_id":owner.device_id});
    let payload =
        json!({"vault_id":vault,"membership_version":1,"previous_digest":null,"manifest":body});
    let signature = sign(&owner.signing, &payload);
    let full = crate::auth::serialize_signed_membership_record(
        &vault,
        json!(1),
        Value::Null,
        &body,
        &signature,
    )
    .unwrap();
    let digest = crate::sha256_hex(&crate::jcs(&payload).unwrap());
    exec(
        world,
        "INSERT INTO membership_manifests(vault_id,membership_version,manifest_json,digest,signer_device_id,signature,created_at) VALUES(?,1,?,?,?,?,'2026-01-01T00:00:00Z')",
        &[&vault, &full, &digest, &owner.device_id, &signature],
    )
    .await;
    vault
}

async fn team() -> Team {
    let world = World::new().await;
    let owner = world.account("owner@example.test").await;
    let manager = world.account("manager@example.test").await;
    let second = world.account("second@example.test").await;
    let editor = world.account("editor@example.test").await;
    let viewer = world.account("viewer@example.test").await;
    let vault = signed_vault(
        &world,
        &owner,
        &[
            (&manager, "editor"),
            (&second, "editor"),
            (&editor, "editor"),
            (&viewer, "viewer"),
        ],
    )
    .await;
    Team {
        world,
        vault,
        owner,
        manager,
        second,
        editor,
        viewer,
    }
}

async fn report(world: &World, account: &Account) -> (StatusCode, Value) {
    let mut body = json!({"format":"atermius-membership-roles-v2","account_id":account.user_id,"device_id":account.device_id});
    body["signature"] = json!(sign(&account.signing, &body));
    world
        .bearer(
            account,
            Method::PUT,
            "/api/v1/devices/membership-roles",
            Some(body),
        )
        .await
}

async fn head(world: &World, vault: &str) -> Head {
    let (version, digest, stored): (i64, String, String) = sqlx::query_as(
        "SELECT membership_version,digest,manifest_json FROM membership_manifests WHERE vault_id=? ORDER BY membership_version DESC LIMIT 1",
    )
    .bind(vault)
    .fetch_one(&world.state.db)
    .await
    .unwrap();
    let body = serde_json::from_str::<Value>(&stored).unwrap()["manifest"].clone();
    let epoch = body["key_epoch"].as_i64().unwrap();
    Head {
        version,
        epoch,
        digest,
        body,
    }
}

/// The current body, without step markers, signed next by `signer`.
fn next_body(head: &Head, signer: &Account) -> Value {
    let mut body = head.body.clone();
    let object = body.as_object_mut().unwrap();
    object.remove("ownership_transfer");
    object.remove("succession");
    body["signer_device_id"] = json!(signer.device_id);
    body
}

fn member<'a>(body: &'a mut Value, account: &Account) -> &'a mut serde_json::Map<String, Value> {
    body["members"]
        .as_array_mut()
        .unwrap()
        .iter_mut()
        .find(|m| m["user_id"] == json!(account.user_id))
        .unwrap()
        .as_object_mut()
        .unwrap()
}

fn membership(vault: &str, head: &Head, signer: &Account, body: &Value) -> Value {
    let version = head.version + 1;
    let payload = json!({"vault_id":vault,"membership_version":version,"previous_digest":head.digest,"manifest":body});
    json!({"membership_version":version,"previous_digest":head.digest,"manifest":body,"signature":sign(&signer.signing, &payload)})
}

fn key_envelope(
    vault: &str,
    epoch: i64,
    version: i64,
    recipient: &str,
    signer_device: &str,
    key: &SigningKey,
) -> Value {
    let envelope = json!({"version":1,"suite":"crypto_box_seal","ciphertext":"c2VhbGVk"});
    let payload = json!({"vault_id":vault,"recipient_device_id":recipient,"key_epoch":epoch,"membership_version":version,"envelope":envelope});
    json!({"recipient_device_id":recipient,"key_epoch":epoch,"membership_version":version,"envelope":envelope,"signature":sign(key, &payload),"signer_device_id":signer_device})
}

/// A rotation body: one envelope for each active device of each member that is
/// active in `body` and whose account is active.
async fn rotation(team: &Team, signer: &Account, mut body: Value) -> Value {
    let head = head(&team.world, &team.vault).await;
    let epoch = head.epoch + 1;
    body["key_epoch"] = json!(epoch);
    let mut envelopes = Vec::new();
    for m in body["members"].as_array().unwrap() {
        if m["state"] != "active" {
            continue;
        }
        let devices: Vec<String> = sqlx::query_scalar(
            "SELECT d.device_id FROM devices d JOIN users u ON u.user_id=d.user_id WHERE d.user_id=? AND d.status='active' AND u.status='active'",
        )
        .bind(m["user_id"].as_str().unwrap())
        .fetch_all(&team.world.state.db)
        .await
        .unwrap();
        for device in devices {
            envelopes.push(key_envelope(
                &team.vault,
                epoch,
                head.version + 1,
                &device,
                &signer.device_id,
                &signer.signing,
            ));
        }
    }
    json!({"new_epoch":epoch,"membership":membership(&team.vault, &head, signer, &body),"key_envelopes":envelopes})
}

async fn post(team: &Team, account: &Account, tail: &str, body: Value) -> (StatusCode, Value) {
    let path = format!("/api/v1/vaults/{}/{tail}", team.vault);
    team.world
        .bearer(account, Method::POST, &path, Some(body))
        .await
}

async fn rotate(
    team: &Team,
    signer: &Account,
    change: impl FnOnce(&mut Value),
) -> (StatusCode, Value) {
    let mut body = next_body(&head(&team.world, &team.vault).await, signer);
    change(&mut body);
    let request = rotation(team, signer, body).await;
    post(team, signer, "keys/rotate", request).await
}

async fn put_managers(
    team: &Team,
    signer: &Account,
    change: impl FnOnce(&mut Value),
) -> (StatusCode, Value) {
    let head = head(&team.world, &team.vault).await;
    let mut body = next_body(&head, signer);
    change(&mut body);
    let request = json!({"membership":membership(&team.vault, &head, signer, &body)});
    let path = format!("/api/v1/vaults/{}/managers", team.vault);
    team.world
        .bearer(signer, Method::PUT, &path, Some(request))
        .await
}

fn set_manager(body: &mut Value, account: &Account, on: bool) {
    let entry = member(body, account);
    if on {
        entry.insert("manager".into(), json!(true));
    } else {
        entry.remove("manager");
    }
}

async fn ready(team: &Team) {
    for account in [
        &team.owner,
        &team.manager,
        &team.second,
        &team.editor,
        &team.viewer,
    ] {
        assert_eq!(report(&team.world, account).await.0, StatusCode::OK);
    }
}

/// Appoints `manager` and `second`.
async fn managed_team() -> Team {
    let team = team().await;
    ready(&team).await;
    let (status, value) = put_managers(&team, &team.owner, |body| {
        set_manager(body, &team.manager, true);
        set_manager(body, &team.second, true);
    })
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    team
}

async fn managers(team: &Team) -> Vec<String> {
    sqlx::query_scalar(
        "SELECT user_id FROM vault_members WHERE vault_id=? AND manager=1 ORDER BY user_id",
    )
    .bind(&team.vault)
    .fetch_all(&team.world.state.db)
    .await
    .unwrap()
}

fn sorted(accounts: &[&Account]) -> Vec<String> {
    let mut ids: Vec<String> = accounts.iter().map(|a| a.user_id.clone()).collect();
    ids.sort();
    ids
}

async fn audited(team: &Team, action: &str) -> i64 {
    sqlx::query_scalar(
        "SELECT COUNT(*) FROM audit_events WHERE scope_type='vault' AND scope_id=? AND action=?",
    )
    .bind(&team.vault)
    .bind(action)
    .fetch_one(&team.world.state.db)
    .await
    .unwrap()
}

fn code(value: &Value) -> &str {
    value["error"]["code"].as_str().unwrap_or_default()
}

/// Everything a refused request must leave alone.
async fn snapshot(team: &Team) -> String {
    let rows: Vec<String> = sqlx::query_scalar(
        "SELECT v.owner_user_id||':'||v.active_epoch||':'||v.membership_version||':'||m.user_id||':'||m.role||':'||m.state||':'||m.manager||':'||\
         (SELECT COUNT(*) FROM invitations i WHERE i.vault_id=v.vault_id)||':'||(SELECT COUNT(*) FROM cloud_key_deliveries d WHERE d.vault_id=v.vault_id) \
         FROM vaults v JOIN vault_members m ON m.vault_id=v.vault_id WHERE v.vault_id=? ORDER BY m.user_id",
    )
    .bind(&team.vault)
    .fetch_all(&team.world.state.db)
    .await
    .unwrap();
    rows.join("\n")
}

/// An invitation for `recipient`, signed by `signer`.
async fn invitation(team: &Team, signer: &Account, recipient: &Account, role: &str) -> Value {
    let head = head(&team.world, &team.vault).await;
    let mut body = next_body(&head, signer);
    let members = body["members"].as_array_mut().unwrap();
    members.retain(|m| m["user_id"] != json!(recipient.user_id));
    members.push(entry(recipient, role));
    json!({
        "role": role,
        "recipient_device_id": recipient.device_id,
        "recipient_encryption_public_key": URL_SAFE_NO_PAD.encode([5_u8; 32]),
        "key_envelope": key_envelope(&team.vault, head.epoch, head.version + 1, &recipient.device_id, &signer.device_id, &signer.signing),
        "membership": membership(&team.vault, &head, signer, &body),
    })
}

async fn get(team: &Team, account: &Account, tail: &str) -> (StatusCode, Value) {
    let path = format!("/api/v1/vaults/{}/{tail}", team.vault);
    team.world.bearer(account, Method::GET, &path, None).await
}

#[tokio::test]
async fn device_reports_must_be_the_callers_own_signed_statement() {
    let world = World::new().await;
    let user = world.account("a@example.test").await;
    let other = world.account("b@example.test").await;
    for _ in 0..2 {
        let (status, value) = report(&world, &user).await;
        assert_eq!((status, value), (StatusCode::OK, json!({"accepted":true})));
    }
    let path = "/api/v1/devices/membership-roles";
    let good = json!({"format":"atermius-membership-roles-v2","account_id":user.user_id,"device_id":user.device_id});
    // Another account's or device's statement, a wrong key, an extra field.
    let mut foreign = good.clone();
    foreign["device_id"] = json!(other.device_id);
    foreign["signature"] = json!(sign(&user.signing, &foreign));
    assert_eq!(
        world
            .bearer(&user, Method::PUT, path, Some(foreign))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    let mut forged = good.clone();
    forged["signature"] = json!(sign(&other.signing, &good));
    assert!(
        world
            .bearer(&user, Method::PUT, path, Some(forged))
            .await
            .0
            .is_client_error()
    );
    let mut extra = good.clone();
    extra["signature"] = json!(sign(&user.signing, &good));
    extra["revision"] = json!(1);
    assert!(
        world
            .bearer(&user, Method::PUT, path, Some(extra))
            .await
            .0
            .is_client_error()
    );
    assert_eq!(
        number(&world, "SELECT COUNT(*) FROM device_membership_roles", &[]).await,
        1
    );
    let (_, _, info) = world
        .call(Method::GET, "/api/v1/instance", HeaderMap::new(), None)
        .await;
    assert!(
        info["capabilities"]
            .as_array()
            .unwrap()
            .contains(&json!("membership_roles_v2"))
    );
}

#[tokio::test]
async fn only_the_owner_appoints_and_only_when_every_device_is_ready() {
    let team = team().await;
    let appoint = |body: &mut Value| set_manager(body, &team.manager, true);
    for account in [&team.owner, &team.manager, &team.second, &team.viewer] {
        assert_eq!(report(&team.world, account).await.0, StatusCode::OK);
    }
    let (status, value) = put_managers(&team, &team.owner, appoint).await;
    assert_eq!(
        (status, code(&value)),
        (StatusCode::CONFLICT, "MANAGER_DEVICES_NOT_READY")
    );
    let (_, seen) = get(&team, &team.owner, "managers").await;
    assert_eq!(
        seen["unready_devices"][0]["username"],
        "editor@example.test"
    );
    assert_eq!(seen["owner"]["status"], "active");
    assert_eq!(
        get(&team, &team.viewer, "managers").await.1["unready_devices"],
        json!([])
    );
    let stranger = team.world.account("stranger@example.test").await;
    assert_eq!(
        get(&team, &stranger, "managers").await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        put_managers(&team, &stranger, appoint).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(report(&team.world, &team.editor).await.0, StatusCode::OK);

    let before = snapshot(&team).await;
    let (status, value) = put_managers(&team, &team.editor, appoint).await;
    assert_eq!(
        (status, code(&value)),
        (StatusCode::FORBIDDEN, "VAULT_ROLE_REQUIRED")
    );
    // Nothing but the flag may differ, and it goes on active editors only.
    for change in [
        &(|body: &mut Value| set_manager(body, &team.viewer, true)) as &dyn Fn(&mut Value),
        &|body: &mut Value| {
            set_manager(body, &team.manager, true);
            member(body, &team.viewer).insert("role".into(), json!("editor"));
        },
        &|body: &mut Value| {
            set_manager(body, &team.manager, true);
            body["key_epoch"] = json!(2);
        },
        &|body: &mut Value| {
            set_manager(body, &team.manager, true);
            body["display_name_envelope"]["ciphertext"] = json!("b3RoZXI");
        },
        &|body: &mut Value| {
            member(body, &team.manager).insert("manager".into(), json!(false));
        },
        &|_: &mut Value| {},
    ] {
        let (status, value) = put_managers(&team, &team.owner, change).await;
        assert_eq!(
            (status, code(&value)),
            (StatusCode::UNPROCESSABLE_ENTITY, "INVALID_ENVELOPE"),
            "{value}"
        );
    }
    exec(&team.world, "INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) VALUES(?,?,'viewer',0)", &[&team.vault, &team.manager.user_id]).await;
    let (status, value) = put_managers(&team, &team.owner, appoint).await;
    assert_eq!(
        (status, code(&value)),
        (StatusCode::CONFLICT, "MANAGER_NOT_ELIGIBLE")
    );
    exec(&team.world, "DELETE FROM cloud_member_restrictions", &[]).await;
    assert_eq!(snapshot(&team).await, before);

    let (status, value) = put_managers(&team, &team.owner, appoint).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(value["membership_version"], 2);
    assert_eq!(value["managers"][0]["username"], "manager@example.test");
    assert_eq!(managers(&team).await, sorted(&[&team.manager]));
    assert_eq!(audited(&team, "vault.manager_appointed").await, 1);
    // Taking it away never waits for devices.
    exec(&team.world, "DELETE FROM device_membership_roles", &[]).await;
    let (status, value) = put_managers(&team, &team.owner, |body| {
        set_manager(body, &team.manager, false)
    })
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert!(managers(&team).await.is_empty());
    assert_eq!(audited(&team, "vault.manager_removed").await, 1);
}

#[tokio::test]
async fn a_device_unused_for_thirty_days_does_not_block_appointing() {
    let team = team().await;
    for account in [&team.owner, &team.manager, &team.second, &team.viewer] {
        assert_eq!(report(&team.world, account).await.0, StatusCode::OK);
    }
    // The editor's only device never reported.
    let seen = get(&team, &team.owner, "managers").await.1;
    assert_eq!(seen["unready_devices"][0]["username"], "editor@example.test");
    assert!(seen["unready_devices"][0]["last_used_at"].is_string());
    // Another member's device id is not given out.
    assert!(seen["unready_devices"][0].get("device_id").is_none());
    assert_eq!(seen["dormant_devices"], json!([]));

    // Last refresh 31 days ago: its session ran out a day ago.
    let used = |days: i64| {
        (chrono::Utc::now() + chrono::Duration::days(30 - days)).to_rfc3339()
    };
    let set = "UPDATE sessions SET refresh_expires_at=? WHERE device_id=?";
    let old = "UPDATE devices SET created_at='2026-01-01T00:00:00Z' WHERE device_id=?";
    exec(&team.world, old, &[&team.editor.device_id]).await;
    exec(&team.world, set, &[&used(29), &team.editor.device_id]).await;
    let appoint = |body: &mut Value| set_manager(body, &team.manager, true);
    assert_eq!(code(&put_managers(&team, &team.owner, appoint).await.1), "MANAGER_DEVICES_NOT_READY");

    exec(&team.world, set, &[&used(31), &team.editor.device_id]).await;
    let seen = get(&team, &team.owner, "managers").await.1;
    assert_eq!(seen["unready_devices"], json!([]));
    assert_eq!(seen["dormant_devices"][0]["username"], "editor@example.test");
    let (status, value) = put_managers(&team, &team.owner, appoint).await;
    assert_eq!(status, StatusCode::OK, "{value}");

    // The caller's own carry an id, so they can be removed from here.
    exec(&team.world, "DELETE FROM device_membership_roles WHERE device_id=?", &[&team.owner.device_id]).await;
    let seen = get(&team, &team.owner, "managers").await.1;
    assert_eq!(seen["unready_devices"][0]["device_id"], json!(team.owner.device_id));
}

#[tokio::test]
async fn at_most_ten_managers() {
    let world = World::new().await;
    let owner = world.account("owner@example.test").await;
    let mut editors = Vec::new();
    for index in 0..11 {
        editors.push(world.account(&format!("e{index}@example.test")).await);
    }
    let members: Vec<(&Account, &str)> = editors.iter().map(|a| (a, "editor")).collect();
    let vault = signed_vault(&world, &owner, &members).await;
    for account in editors.iter().chain([&owner]) {
        report(&world, account).await;
    }
    let version = head(&world, &vault).await;
    let mut body = next_body(&version, &owner);
    for account in &editors {
        set_manager(&mut body, account, true);
    }
    let request = json!({"membership":membership(&vault, &version, &owner, &body)});
    let (status, value) = world
        .bearer(
            &owner,
            Method::PUT,
            &format!("/api/v1/vaults/{vault}/managers"),
            Some(request),
        )
        .await;
    assert_eq!(
        (status, code(&value)),
        (StatusCode::CONFLICT, "MANAGER_LIMIT")
    );
}

/// Everyone who is not an effective manager is refused on every manager route.
#[tokio::test]
async fn others_are_refused_on_every_manager_route() {
    let team = managed_team().await;
    let former = team.world.account("former@example.test").await;
    let elsewhere = team.world.account("elsewhere@example.test").await;
    let stranger = team.world.account("stranger@example.test").await;
    let invitee = team.world.account("invitee@example.test").await;
    // `former` was a manager here; `elsewhere` manages another Vault and is a
    // plain editor here; `second` is now restricted by an organization.
    let other = signed_vault(&team.world, &team.owner, &[(&elsewhere, "editor")]).await;
    exec(
        &team.world,
        "UPDATE vault_members SET manager=1 WHERE vault_id=? AND user_id=?",
        &[&other, &elsewhere.user_id],
    )
    .await;
    let (status, value) = post(
        &team,
        &team.owner,
        "invitations",
        invitation(&team, &team.owner, &former, "editor").await,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let token = value["token"].clone();
    assert_eq!(
        team.world
            .bearer(
                &former,
                Method::POST,
                "/api/v1/invitations/accept",
                Some(json!({"token":token}))
            )
            .await
            .0,
        StatusCode::OK
    );
    report(&team.world, &former).await;
    assert_eq!(
        put_managers(&team, &team.owner, |b| set_manager(b, &former, true))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        put_managers(&team, &team.owner, |b| set_manager(b, &former, false))
            .await
            .0,
        StatusCode::OK
    );
    let (status, value) = post(
        &team,
        &team.owner,
        "invitations",
        invitation(&team, &team.owner, &elsewhere, "editor").await,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(
        team.world
            .bearer(
                &elsewhere,
                Method::POST,
                "/api/v1/invitations/accept",
                Some(json!({"token":value["token"]}))
            )
            .await
            .0,
        StatusCode::OK
    );
    exec(&team.world, "INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) VALUES(?,?,'viewer',0)", &[&team.vault, &team.second.user_id]).await;

    for account in [
        &team.editor,
        &team.viewer,
        &former,
        &team.second,
        &elsewhere,
        &stranger,
    ] {
        let name = account.user_id.clone();
        let before = snapshot(&team).await;
        let invite = post(
            &team,
            account,
            "invitations",
            invitation(&team, account, &invitee, "viewer").await,
        )
        .await;
        let rotate = rotate(&team, account, |_| {}).await;
        let delivery = post(&team, account, "key-deliveries", json!({"invitation_id":Uuid::new_v4().to_string(),"recipient_device_id":invitee.device_id,"sealed_token":"abc"})).await;
        let distribution = get(&team, account, "key-distribution").await;
        let appoint = put_managers(&team, account, |b| set_manager(b, &team.editor, true)).await;
        exec(
            &team.world,
            "UPDATE users SET status='disabled' WHERE user_id=?",
            &[&team.owner.user_id],
        )
        .await;
        assert_eq!(
            get(&team, account, "managers").await.1["can_succeed"]
                .as_bool()
                .unwrap_or(false),
            false,
            "{name}"
        );
        let request = succession(&team, account).await;
        let succeed = post(&team, account, "succession", request).await;
        exec(
            &team.world,
            "UPDATE users SET status='active' WHERE user_id=?",
            &[&team.owner.user_id],
        )
        .await;
        for (route, (status, value)) in [
            ("invite", invite),
            ("rotate", rotate),
            ("delivery", delivery),
            ("distribution", distribution),
            ("appoint", appoint),
            ("succession", succeed),
        ] {
            assert!(
                status == StatusCode::FORBIDDEN || status == StatusCode::NOT_FOUND,
                "{name} {route}: {status} {value}"
            );
            if account.user_id == stranger.user_id {
                assert_eq!(status, StatusCode::NOT_FOUND, "{route}");
            }
        }
        assert_eq!(snapshot(&team).await, before);
    }
}

/// The succession request `signer` would send.
async fn succession(team: &Team, signer: &Account) -> Value {
    let head = head(&team.world, &team.vault).await;
    let mut body = next_body(&head, signer);
    let former = member(&mut body, &team.owner);
    former.insert("role".into(), json!("editor"));
    former.insert("state".into(), json!("revoked"));
    if body["members"]
        .as_array()
        .unwrap()
        .iter()
        .any(|m| m["user_id"] == json!(signer.user_id))
    {
        let successor = member(&mut body, signer);
        successor.insert("role".into(), json!("owner"));
        successor.remove("manager");
    }
    body["succession"] = json!({"from_user_id":team.owner.user_id,"to_user_id":signer.user_id});
    rotation(team, signer, body).await
}

#[tokio::test]
async fn a_manager_looks_after_editors_and_viewers_only() {
    let team = managed_team().await;
    let manager = &team.manager;
    let before = snapshot(&team).await;
    for change in [
        // The owner, another manager, and the manager themselves.
        &(|body: &mut Value| {
            member(body, &team.owner).insert("state".into(), json!("revoked"));
            member(body, &team.owner).insert("role".into(), json!("editor"));
        }) as &dyn Fn(&mut Value),
        &|body: &mut Value| {
            member(body, &team.owner).insert("encryption_key_fingerprint".into(), json!("other"));
        },
        &|body: &mut Value| set_manager(body, &team.second, false),
        &|body: &mut Value| {
            member(body, &team.second).insert("state".into(), json!("revoked"));
            set_manager(body, &team.second, false);
        },
        &|body: &mut Value| set_manager(body, manager, false),
        &|body: &mut Value| {
            member(body, manager).insert("role".into(), json!("owner"));
            set_manager(body, manager, false);
        },
        &|body: &mut Value| {
            member(body, &team.editor).insert("note".into(), json!("x"));
        },
        &|body: &mut Value| body["extra"] = json!(true),
        &|body: &mut Value| {
            body["members"]
                .as_array_mut()
                .unwrap()
                .retain(|m| m["user_id"] != json!(team.viewer.user_id));
        },
        &|body: &mut Value| {
            body["succession"] =
                json!({"from_user_id":team.owner.user_id,"to_user_id":manager.user_id});
        },
    ] {
        let (status, value) = rotate(&team, manager, |body| change(body)).await;
        assert!(status.is_client_error(), "{value}");
    }
    // Appointing through a rotation is refused by name, also for the owner.
    for signer in [manager, &team.owner] {
        let (status, value) =
            rotate(&team, signer, |body| set_manager(body, &team.editor, true)).await;
        assert_eq!(
            (status, code(&value)),
            (StatusCode::BAD_REQUEST, "INVALID_ENVELOPE"),
            "{value}"
        );
    }
    // Envelopes signed by someone else's device.
    let head_now = head(&team.world, &team.vault).await;
    let mut request = rotation(&team, manager, next_body(&head_now, manager)).await;
    let first = request["key_envelopes"][0].clone();
    request["key_envelopes"][0] = key_envelope(
        &team.vault,
        head_now.epoch + 1,
        head_now.version + 1,
        first["recipient_device_id"].as_str().unwrap(),
        &team.owner.device_id,
        &team.owner.signing,
    );
    assert_eq!(
        post(&team, manager, "keys/rotate", request).await.0,
        StatusCode::FORBIDDEN
    );
    // A second device of the manager that was revoked signs the manifest.
    let spare = SigningKey::generate(&mut rand::rngs::OsRng);
    let spare_id = Uuid::new_v4().to_string();
    exec(&team.world, "INSERT INTO devices(device_id,user_id,name,signing_public_key,encryption_public_key,status,created_at) VALUES(?,?,'spare',?,?,'revoked','2026-01-01T00:00:00Z')",
        &[&spare_id, &manager.user_id, &URL_SAFE_NO_PAD.encode(spare.verifying_key().as_bytes()), &URL_SAFE_NO_PAD.encode([5_u8; 32])]).await;
    let spare_account = Account {
        user_id: manager.user_id.clone(),
        device_id: spare_id,
        access: manager.access.clone(),
        signing: spare,
    };
    let mut body = next_body(&head_now, manager);
    body["signer_device_id"] = json!(spare_account.device_id);
    let mut request = rotation(&team, manager, body.clone()).await;
    request["membership"] = membership(&team.vault, &head_now, &spare_account, &body);
    assert!(
        post(&team, manager, "keys/rotate", request)
            .await
            .0
            .is_client_error()
    );
    assert_eq!(snapshot(&team).await, before);

    let (status, value) = rotate(&team, manager, |body| {
        member(body, &team.editor).insert("role".into(), json!("viewer"));
        member(body, &team.viewer).insert("state".into(), json!("revoked"));
    })
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(value["owner_user_id"], json!(team.owner.user_id));
    assert_eq!(
        managers(&team).await,
        sorted(&[&team.manager, &team.second])
    );
    assert_eq!(audited(&team, "vault.member_revoked").await, 1);
    let viewer = number(
        &team.world,
        "SELECT COUNT(*) FROM vault_members WHERE vault_id=? AND user_id=? AND state='revoked'",
        &[&team.vault, &team.viewer.user_id],
    )
    .await;
    assert_eq!(viewer, 1);
    // Ordinary work is still refused to the manager elsewhere.
    for (method, tail) in [
        (Method::DELETE, "organization"),
        (Method::GET, "share-links"),
        (Method::GET, "share-capsules"),
    ] {
        let path = format!("/api/v1/vaults/{}/{tail}", team.vault);
        let (status, value) = team.world.bearer(manager, method, &path, None).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{tail} {value}");
    }
    let request = rotation(
        &team,
        manager,
        next_body(&head(&team.world, &team.vault).await, manager),
    )
    .await;
    let mut transfer = request.clone();
    transfer["new_owner_user_id"] = json!(team.editor.user_id);
    assert_eq!(
        post(&team, manager, "ownership/transfer", transfer).await.0,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test]
async fn a_demotion_beats_a_manager_step_signed_before_it() {
    let team = managed_team().await;
    let mut body = next_body(&head(&team.world, &team.vault).await, &team.manager);
    member(&mut body, &team.editor).insert("role".into(), json!("viewer"));
    let request = rotation(&team, &team.manager, body).await;
    assert_eq!(
        put_managers(&team, &team.owner, |b| set_manager(b, &team.manager, false))
            .await
            .0,
        StatusCode::OK
    );
    let (status, value) = post(&team, &team.manager, "keys/rotate", request).await;
    assert_eq!(
        (status, code(&value)),
        (StatusCode::FORBIDDEN, "VAULT_ROLE_REQUIRED")
    );
}

#[tokio::test]
async fn owner_steps_keep_or_drop_managers_and_never_add_them() {
    let team = managed_team().await;
    // An older owner app drops the field: that is a removal, not an error.
    let (status, value) = rotate(&team, &team.owner, |body| {
        set_manager(body, &team.second, false)
    })
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(managers(&team).await, sorted(&[&team.manager]));
    assert_eq!(audited(&team, "vault.manager_removed").await, 1);
    let (status, value) = rotate(&team, &team.owner, |body| {
        member(body, &team.editor).insert("manager".into(), json!(false));
    })
    .await;
    assert_eq!(code(&value), "INVALID_ENVELOPE", "{status} {value}");

    // Transfer: the new owner loses it, everybody else keeps it.
    assert_eq!(
        put_managers(&team, &team.owner, |b| set_manager(b, &team.second, true))
            .await
            .0,
        StatusCode::OK
    );
    async fn transfer(team: &Team, drop_other: bool) -> (StatusCode, Value) {
        let mut body = next_body(&head(&team.world, &team.vault).await, &team.owner);
        member(&mut body, &team.owner).insert("role".into(), json!("editor"));
        member(&mut body, &team.manager).insert("role".into(), json!("owner"));
        set_manager(&mut body, &team.manager, false);
        if drop_other {
            set_manager(&mut body, &team.second, false);
        }
        body["ownership_transfer"] =
            json!({"from_user_id":team.owner.user_id,"to_user_id":team.manager.user_id});
        let mut request = rotation(team, &team.owner, body).await;
        request["new_owner_user_id"] = json!(team.manager.user_id);
        post(team, &team.owner, "ownership/transfer", request).await
    }
    let (status, value) = transfer(&team, true).await;
    assert_eq!(
        (status, code(&value)),
        (StatusCode::UNPROCESSABLE_ENTITY, "INVALID_ENVELOPE"),
        "{value}"
    );
    let (status, value) = transfer(&team, false).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(managers(&team).await, sorted(&[&team.second]));
}

#[tokio::test]
async fn a_managers_invitation_and_delivery_work_while_their_authority_lasts() {
    let team = managed_team().await;
    let invitee = team.world.account("invitee@example.test").await;
    let later = team.world.account("later@example.test").await;
    let (_, org) = team
        .world
        .bearer(
            &team.owner,
            Method::POST,
            "/api/v1/orgs",
            Some(json!({"name":"Ops"})),
        )
        .await;
    let org_id = org["org_id"].as_str().unwrap().to_owned();
    for account in [&invitee, &later, &team.manager] {
        exec(&team.world, "INSERT INTO cloud_org_members(org_id,user_id,role,joined_at) VALUES(?,?,'member','2026-01-01T00:00:00Z')", &[&org_id, &account.user_id]).await;
    }
    let path = format!("/api/v1/vaults/{}/organization", team.vault);
    assert_eq!(
        team.world
            .bearer(
                &team.owner,
                Method::PUT,
                &path,
                Some(json!({"org_id":org_id}))
            )
            .await
            .0,
        StatusCode::OK
    );
    for (index, account) in [&invitee, &later].into_iter().enumerate() {
        let path = format!(
            "/api/v1/vaults/{}/grants/user/{}",
            team.vault, account.user_id
        );
        let (status, value) = team
            .world
            .bearer(
                &team.owner,
                Method::PUT,
                &path,
                Some(json!({"role":"viewer","expected_grants_revision":index + 1})),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{value}");
    }
    let (status, value) = get(&team, &team.manager, "key-distribution").await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(value["pending_additions"].as_array().unwrap().len(), 2);

    let (status, value) = post(
        &team,
        &team.manager,
        "invitations",
        invitation(&team, &team.manager, &invitee, "viewer").await,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let delivery = json!({"invitation_id":value["invitation_id"],"recipient_device_id":invitee.device_id,"sealed_token":"c2VhbGVk"});
    let (status, delivered) = post(&team, &team.manager, "key-deliveries", delivery).await;
    assert_eq!(status, StatusCode::CREATED, "{delivered}");
    let (status, accepted) = team
        .world
        .bearer(
            &invitee,
            Method::POST,
            "/api/v1/invitations/accept",
            Some(json!({"token":value["token"]})),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{accepted}");

    // The organization lowers the manager's own access: no new manifest, but
    // their pending invitation lapses.
    let (status, value) = post(
        &team,
        &team.manager,
        "invitations",
        invitation(&team, &team.manager, &later, "viewer").await,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    exec(&team.world, "INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) VALUES(?,?,'viewer',0)", &[&team.vault, &team.manager.user_id]).await;
    let (status, refused) = team
        .world
        .bearer(
            &later,
            Method::POST,
            "/api/v1/invitations/accept",
            Some(json!({"token":value["token"]})),
        )
        .await;
    assert_eq!(
        (status, code(&refused)),
        (StatusCode::CONFLICT, "INVITATION_STALE")
    );
}

#[tokio::test]
async fn a_manager_takes_over_only_from_a_disabled_owner_and_only_once() {
    let team = managed_team().await;
    let (_, org) = team
        .world
        .bearer(
            &team.owner,
            Method::POST,
            "/api/v1/orgs",
            Some(json!({"name":"Ops"})),
        )
        .await;
    let org_id = org["org_id"].as_str().unwrap().to_owned();
    let path = format!("/api/v1/vaults/{}/organization", team.vault);
    assert_eq!(
        team.world
            .bearer(
                &team.owner,
                Method::PUT,
                &path,
                Some(json!({"org_id":org_id}))
            )
            .await
            .0,
        StatusCode::OK
    );

    let request = succession(&team, &team.manager).await;
    let (status, value) = post(&team, &team.manager, "succession", request).await;
    assert_eq!(
        (status, code(&value)),
        (StatusCode::CONFLICT, "VAULT_OWNER_ACTIVE"),
        "{value}"
    );
    let (status, todo) = team
        .world
        .bearer(
            &team.owner,
            Method::GET,
            &format!("/api/v1/orgs/{org_id}/todo"),
            None,
        )
        .await;
    assert_eq!(
        (status, todo["inactive_owner"].clone()),
        (StatusCode::OK, json!([]))
    );
    // An organization admin sees who can take over once the owner is disabled.
    let admin = team.world.account("orgadmin@example.test").await;
    exec(&team.world, "INSERT INTO cloud_org_members(org_id,user_id,role,joined_at) VALUES(?,?,'admin','2026-01-01T00:00:00Z')", &[&org_id, &admin.user_id]).await;

    exec(
        &team.world,
        "UPDATE users SET status='disabled' WHERE user_id=?",
        &[&team.owner.user_id],
    )
    .await;
    // An unrelated disabled account keeps its entry and gets no key.
    exec(
        &team.world,
        "UPDATE users SET status='disabled' WHERE user_id=?",
        &[&team.viewer.user_id],
    )
    .await;
    let mut tx = team.world.state.db.begin().await.unwrap();
    let offboarding = crate::cloud_orgs::offboarding_tx(&mut tx, &team.owner.user_id, None)
        .await
        .unwrap();
    drop(tx);
    assert_eq!(
        offboarding["owned_team_vaults"][0]["managers"],
        json!(["manager@example.test", "second@example.test"])
    );
    // Whoever takes over learns who gets no key.
    let overview = get(&team, &team.manager, "managers").await.1;
    assert_eq!(overview["can_succeed"], true);
    let mut unavailable = vec![team.owner.user_id.clone(), team.viewer.user_id.clone()];
    unavailable.sort();
    assert_eq!(overview["unavailable_user_ids"], json!(unavailable));
    let overview = get(&team, &team.editor, "managers").await.1;
    assert_eq!(overview["can_succeed"], false);
    assert_eq!(overview["unavailable_user_ids"], json!([]));

    let (_, todo) = team
        .world
        .bearer(
            &admin,
            Method::GET,
            &format!("/api/v1/orgs/{org_id}/todo"),
            None,
        )
        .await;
    assert_eq!(
        todo["inactive_owner"][0]["managers"],
        json!(["manager@example.test", "second@example.test"])
    );

    // Nothing else may change along the way.
    let mut tampered = next_body(&head(&team.world, &team.vault).await, &team.manager);
    member(&mut tampered, &team.owner).insert("role".into(), json!("editor"));
    member(&mut tampered, &team.owner).insert("state".into(), json!("revoked"));
    member(&mut tampered, &team.manager).insert("role".into(), json!("owner"));
    set_manager(&mut tampered, &team.manager, false);
    set_manager(&mut tampered, &team.second, false);
    tampered["succession"] =
        json!({"from_user_id":team.owner.user_id,"to_user_id":team.manager.user_id});
    let request = rotation(&team, &team.manager, tampered).await;
    assert_eq!(
        post(&team, &team.manager, "succession", request).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );

    // Two managers at once: one of them gets it.
    let first = succession(&team, &team.manager).await;
    let other = succession(&team, &team.second).await;
    let (a, b) = tokio::join!(
        post(&team, &team.manager, "succession", first.clone()),
        post(&team, &team.second, "succession", other)
    );
    let won_first = a.0 == StatusCode::OK;
    assert_ne!(won_first, b.0 == StatusCode::OK, "{a:?} {b:?}");
    let (winner, loser) = if won_first {
        (&team.manager, &team.second)
    } else {
        (&team.second, &team.manager)
    };
    let (status, value) = post(&team, winner, "succession", first).await;
    assert!(status.is_client_error(), "{value}");
    let request = succession(&team, loser).await;
    assert!(
        post(&team, loser, "succession", request)
            .await
            .0
            .is_client_error()
    );

    let owner: String = sqlx::query_scalar("SELECT owner_user_id FROM vaults WHERE vault_id=?")
        .bind(&team.vault)
        .fetch_one(&team.world.state.db)
        .await
        .unwrap();
    assert_eq!(owner, winner.user_id);
    assert_eq!(managers(&team).await, sorted(&[loser]));
    assert_eq!(number(&team.world, "SELECT COUNT(*) FROM vault_members WHERE vault_id=? AND user_id=? AND role='editor' AND state='revoked'", &[&team.vault, &team.owner.user_id]).await, 1);
    // Without a key they wait to be let in, like a pending invitation.
    assert_eq!(
        number(
            &team.world,
            "SELECT COUNT(*) FROM vault_members WHERE vault_id=? AND user_id=? AND state='invited'",
            &[&team.vault, &team.viewer.user_id]
        )
        .await,
        1
    );
    assert_eq!(number(&team.world, "SELECT COUNT(*) FROM vault_key_envelopes WHERE vault_id=? AND recipient_user_id IN (?,?) AND epoch=2", &[&team.vault, &team.viewer.user_id, &team.owner.user_id]).await, 0);
    assert_eq!(
        number(
            &team.world,
            "SELECT COUNT(*) FROM vault_key_envelopes WHERE vault_id=? AND epoch=2",
            &[&team.vault]
        )
        .await,
        3
    );
    assert_eq!(audited(&team, "vault.succession").await, 1);
    let (_, log) = team
        .world
        .bearer(
            winner,
            Method::GET,
            &format!("/api/v1/orgs/{org_id}/audit"),
            None,
        )
        .await;
    // The successor need not belong to the organization.
    assert_eq!(code(&log), "NOT_FOUND");
    let (_, log) = team
        .world
        .bearer(
            &admin,
            Method::GET,
            &format!("/api/v1/orgs/{org_id}/audit"),
            None,
        )
        .await;
    assert_eq!(log["events"][0]["action"], "org.vault_owner_succeeded");
    assert_eq!(log["events"][0]["subject_name"], "owner@example.test");
    assert_eq!(number(&team.world, "SELECT COUNT(*) FROM cloud_audit_events WHERE scope_id=? AND action='org.vault_owner_succeeded' AND actor_user_id=?", &[&org_id, &winner.user_id]).await, 1);
    assert_eq!(
        number(
            &team.world,
            "SELECT COUNT(*) FROM cloud_vault_orgs WHERE vault_id=?",
            &[&team.vault]
        )
        .await,
        1
    );

    // Purging the former owner leaves everyone's keys in place.
    purge(&team.world, &team.owner).await;
    assert_eq!(
        number(
            &team.world,
            "SELECT COUNT(*) FROM vault_key_envelopes WHERE vault_id=? AND epoch=2",
            &[&team.vault]
        )
        .await,
        3
    );
}

#[tokio::test]
async fn a_member_skipped_by_a_succession_is_let_in_again_without_another_key() {
    let team = managed_team().await;
    // The key the viewer held until now, as accepting the invitation stored it.
    exec(&team.world, "INSERT INTO vault_key_envelopes(vault_id,epoch,recipient_user_id,recipient_device_id,envelope,envelope_signature,signer_device_id,membership_version) VALUES(?,1,?,?,'{}','sig',?,1)",
        &[&team.vault, &team.viewer.user_id, &team.viewer.device_id, &team.owner.device_id]).await;
    exec(&team.world, "UPDATE users SET status='disabled' WHERE user_id IN (?,?)", &[&team.owner.user_id, &team.viewer.user_id]).await;
    let request = succession(&team, &team.manager).await;
    assert_eq!(post(&team, &team.manager, "succession", request).await.0, StatusCode::OK);
    exec(&team.world, "UPDATE users SET status='active' WHERE user_id=?", &[&team.viewer.user_id]).await;

    let list = |account| team.world.bearer(account, Method::GET, "/api/v1/vaults", None);
    let (status, seen) = list(&team.viewer).await;
    assert_eq!(status, StatusCode::OK, "{seen}");
    // Not listed as a Vault to open, only as one to wait for.
    assert_eq!(seen["vaults"], json!([]));
    assert_eq!(seen["pending_vaults"][0]["vault_id"], json!(team.vault));
    assert_eq!(seen["pending_vaults"][0]["owner_username"], "manager@example.test");
    assert_eq!(list(&team.editor).await.1["pending_vaults"], json!([]));
    assert_eq!(get(&team, &team.viewer, "members").await.0, StatusCode::NOT_FOUND);

    let waiting = |seen: &Value| {
        seen["members"].as_array().unwrap().iter()
            .filter(|m| m["waiting_for_access"] == true)
            .map(|m| m["user_id"].clone())
            .collect::<Vec<_>>()
    };
    let members = get(&team, &team.manager, "members").await.1;
    assert_eq!(waiting(&members), vec![json!(team.viewer.user_id)]);

    // The ordinary invitation hands the current key over; the epoch stays.
    let epoch = head(&team.world, &team.vault).await.epoch;
    let request = invitation(&team, &team.manager, &team.viewer, "viewer").await;
    let (status, created) = post(&team, &team.manager, "invitations", request).await;
    assert_eq!(status, StatusCode::OK, "{created}");
    assert_eq!(waiting(&get(&team, &team.manager, "members").await.1), Vec::<Value>::new());
    let (status, value) = team
        .world
        .bearer(&team.viewer, Method::POST, "/api/v1/invitations/accept", Some(json!({"token":created["token"]})))
        .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let seen = list(&team.viewer).await.1;
    assert_eq!(seen["vaults"][0]["vault_id"], json!(team.vault));
    assert_eq!(seen["pending_vaults"], json!([]));
    assert_eq!(head(&team.world, &team.vault).await.epoch, epoch);
}

#[tokio::test]
async fn purging_a_manager_keeps_the_keys_they_signed() {
    let team = managed_team().await;
    assert_eq!(rotate(&team, &team.manager, |_| {}).await.0, StatusCode::OK);
    let others =
        "SELECT COUNT(*) FROM vault_key_envelopes WHERE vault_id=? AND recipient_user_id<>?";
    let before = number(&team.world, others, &[&team.vault, &team.manager.user_id]).await;
    assert_eq!(before, 4);
    purge(&team.world, &team.manager).await;
    assert_eq!(
        number(&team.world, others, &[&team.vault, &team.manager.user_id]).await,
        before
    );
}

#[tokio::test]
async fn a_purged_account_does_not_stop_membership_changes() {
    let team = managed_team().await;
    purge(&team.world, &team.second).await;
    purge(&team.world, &team.viewer).await;
    let removed = audited(&team, "vault.manager_removed").await;
    let appointed = audited(&team, "vault.manager_appointed").await;

    // The signed entries stay, for a manager and for the owner.
    let newcomer = team.world.account("newcomer@example.test").await;
    let request = invitation(&team, &team.manager, &newcomer, "viewer").await;
    let (status, value) = post(&team, &team.manager, "invitations", request).await;
    assert!(status.is_success(), "{value}");
    let (status, value) = rotate(&team, &team.manager, |_| {}).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    // The owner may also write down that they are gone.
    let (status, value) = rotate(&team, &team.owner, |body| {
        set_manager(body, &team.second, false);
        for account in [&team.second, &team.viewer] {
            member(body, account).insert("state".into(), json!("revoked"));
        }
    })
    .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(managers(&team).await, sorted(&[&team.manager]));
    assert_eq!(audited(&team, "vault.manager_removed").await, removed);
    assert_eq!(audited(&team, "vault.manager_appointed").await, appointed);

    // An account that exists but is no member still cannot be slipped in.
    let stranger = team.world.account("stranger@example.test").await;
    let (status, _) = rotate(&team, &team.owner, |body| {
        body["members"]
            .as_array_mut()
            .unwrap()
            .push(entry(&stranger, "viewer"));
    })
    .await;
    assert!(status.is_client_error());
    // Nor one that never existed.
    let (status, _) = rotate(&team, &team.owner, |body| {
        let mut unknown = entry(&stranger, "viewer");
        unknown["user_id"] = json!(Uuid::new_v4().to_string());
        body["members"].as_array_mut().unwrap().push(unknown);
    })
    .await;
    assert!(status.is_client_error());
}

async fn purge(world: &World, account: &Account) {
    let now = chrono::Utc::now().timestamp();
    exec(
        world,
        "UPDATE users SET status='deleting' WHERE user_id=?",
        &[&account.user_id],
    )
    .await;
    sqlx::query("INSERT INTO account_deletion_requests(request_id,user_id,requested_at,purge_after,actor_hash) VALUES(?,?,?,?,'opaque-hmac')")
        .bind(Uuid::new_v4().to_string()).bind(&account.user_id).bind(now - 20).bind(now - 10)
        .execute(&world.state.db).await.unwrap();
    crate::account::purge_due_account_deletions(&world.state, now)
        .await
        .unwrap();
    assert_eq!(
        number(
            world,
            "SELECT COUNT(*) FROM users WHERE user_id=?",
            &[&account.user_id]
        )
        .await,
        0
    );
}

#[test]
fn manifest_rules_match_the_client() {
    let [owner, manager, other, editor] =
        [1, 2, 3, 4].map(|n| format!("00000000-0000-4000-8000-00000000000{n}"));
    let row = |id: &str, role: &str| json!({"user_id":id,"role":role,"state":"active"});
    let managing = |id: &str| json!({"user_id":id,"role":"editor","state":"active","manager":true});
    let previous = json!({"key_epoch":3,"display_name_envelope":{"v":1},"signer_device_id":"a",
        "members":[row(&owner, "owner"), managing(&manager), managing(&other), row(&editor, "editor")]});
    let with = |change: &dyn Fn(&mut Value)| {
        let mut next = previous.clone();
        change(&mut next);
        next
    };
    let manager_step =
        |change: &dyn Fn(&mut Value)| validate_manager_step(&previous, &with(change)).is_ok();
    assert!(manager_step(&|_| {}));
    // Adding needs no new key; changing someone with access does.
    assert!(manager_step(&|n| n["members"]
        .as_array_mut()
        .unwrap()
        .push(row("00000000-0000-4000-8000-000000000005", "viewer"))));
    assert!(!manager_step(&|n| n["members"][3]["role"] = json!("viewer")));
    assert!(manager_step(&|n| {
        n["members"][3]["role"] = json!("viewer");
        n["key_epoch"] = json!(4);
    }));
    assert!(!manager_step(&|n| n["key_epoch"] = json!(5)));
    assert!(!manager_step(&|n| n["key_epoch"] = json!(2)));
    assert!(!manager_step(&|n| n["key_epoch"] = json!(3.0)));
    assert!(!manager_step(&|n| {
        n.as_object_mut().unwrap().remove("display_name_envelope");
    }));
    assert!(!manager_step(&|n| n["ownership_transfer"] = json!({})));
    assert!(!manager_step(&|n| {
        n["members"].as_array_mut().unwrap().pop();
    }));
    assert!(!manager_step(&|n| n["members"][3]["manager"] = json!(true)));
    assert!(!manager_step(&|n| n["members"][3]["manager"] = json!(false)));
    assert!(!manager_step(
        &|n| n["members"][0]["state"] = json!("revoked")
    ));

    let next = with(&|n| {
        n["key_epoch"] = json!(4);
        n["members"][0] = json!({"user_id":owner,"role":"editor","state":"revoked"});
        n["members"][1] = row(&manager, "owner");
        n["succession"] = json!({"from_user_id":owner,"to_user_id":manager});
    });
    let takes_over =
        |next: &Value| validate_succession_step(&previous, next, &manager, &owner).is_ok();
    assert!(takes_over(&next));
    assert!(validate_succession_step(&previous, &next, &other, &owner).is_err());
    for (pointer, value) in [
        ("/key_epoch", json!(3)),
        ("/members/0/state", json!("active")),
        ("/members/2/role", json!("viewer")),
        ("/members/3/state", json!("revoked")),
        ("/succession/to_user_id", json!(editor)),
    ] {
        let mut changed = next.clone();
        *changed.pointer_mut(pointer).unwrap() = value;
        assert!(!takes_over(&changed), "{pointer}");
    }
}
