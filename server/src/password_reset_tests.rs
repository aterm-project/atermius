use super::*;
use crate::auth;
use ed25519_dalek::Signer;

fn route(target: &Account) -> String {
    format!("/api/v1/admin/accounts/{}/password-reset", target.user_id)
}

async fn issue(world: &World, actor: &Account, target: &Account) -> String {
    let (status, response) = world
        .bearer(
            actor,
            Method::POST,
            &route(target),
            Some(json!({"login_verifier":password()})),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(response["account_id"], target.user_id);
    let code = response["reset_code"].as_str().unwrap();
    let stored: String =
        sqlx::query_scalar("SELECT code_hash FROM admin_password_resets WHERE user_id=?")
            .bind(&target.user_id)
            .fetch_one(&world.state.db)
            .await
            .unwrap();
    assert_eq!(stored, crate::sha256_hex(code.as_bytes()));
    code.to_string()
}

fn request_for(target: &Account, code: &str) -> Value {
    let reset = json!({
        "account_id": target.user_id, "device_id":target.device_id,
        "encryption_public_key":URL_SAFE_NO_PAD.encode([5u8;32]), "reset_code":code,
        "new_login_verifier":wrong_password(),
        "new_kdf":{"id":"argon2id13","version":1,"salt":URL_SAFE_NO_PAD.encode([3u8;16]),"mem_kib":65536,"iterations":3,"parallelism":1},
        "account_key_envelope":{"version":1,"nonce":URL_SAFE_NO_PAD.encode([4u8;24]),"ciphertext":URL_SAFE_NO_PAD.encode([5u8;48])}
    });
    let bytes = crate::jcs(&json!({"protocol":"admin_password_reset_v1", "reset":reset})).unwrap();
    json!({"reset": reset, "signature":URL_SAFE_NO_PAD.encode(target.signing.sign(&bytes).to_bytes())})
}

async fn redeem(world: &World, body: &Value) -> StatusCode {
    world
        .call(
            Method::POST,
            "/api/v1/auth/password-reset",
            Default::default(),
            Some(body.clone()),
        )
        .await
        .0
}

#[tokio::test]
async fn reset_requires_reauthentication_and_excludes_self_inactive_and_recovery() {
    let w = world().await;
    let c = cast(&w).await;
    for (target, body, status) in [
        (
            &c.root,
            json!({"login_verifier":password()}),
            StatusCode::CONFLICT,
        ),
        (
            &c.disabled,
            json!({"login_verifier":password()}),
            StatusCode::NOT_FOUND,
        ),
        (&c.member, json!({}), StatusCode::BAD_REQUEST),
        (
            &c.member,
            json!({"login_verifier":wrong_password()}),
            StatusCode::UNAUTHORIZED,
        ),
    ] {
        assert_eq!(
            w.bearer(&c.root, Method::POST, &route(target), Some(body))
                .await
                .0,
            status
        );
    }
    exec(
        &w,
        "INSERT INTO account_recovery VALUES(?,1,'a','b','c','d',1,1)",
        &[&c.member.user_id],
    )
    .await;
    let (_, response) = w
        .bearer(
            &c.root,
            Method::POST,
            &route(&c.member),
            Some(json!({"login_verifier":password()})),
        )
        .await;
    assert_eq!(error_code(&response), "RESET_USE_RECOVERY");
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM admin_password_resets WHERE issued_by=?",
            &c.root.user_id
        )
        .await,
        0
    );
}

#[tokio::test]
async fn revoked_authority_and_stale_codes_cannot_reset_a_password() {
    let w = world().await;
    let c = cast(&w).await;
    let user = &c.member;
    let code = issue(&w, &c.admin, user).await;
    let req = request_for(user, &code);
    let fresh = issue(&w, &c.admin, user).await;
    assert_eq!(redeem(&w, &req).await, StatusCode::UNAUTHORIZED);
    let req = request_for(user, &fresh);
    exec(
        &w,
        "UPDATE admin_password_resets SET expires_at=0 WHERE user_id=?",
        &[&user.user_id],
    )
    .await;
    assert_eq!(redeem(&w, &req).await, StatusCode::UNAUTHORIZED);
    let req = request_for(user, &issue(&w, &c.admin, user).await);
    exec(
        &w,
        "UPDATE auth_credentials SET credential_version=credential_version+1 WHERE user_id=?",
        &[&user.user_id],
    )
    .await;
    assert_eq!(redeem(&w, &req).await, StatusCode::UNAUTHORIZED);
    let req = request_for(user, &issue(&w, &c.admin, user).await);
    exec(
        &w,
        "DELETE FROM instance_roles WHERE user_id=?",
        &[&c.admin.user_id],
    )
    .await;
    assert_eq!(redeem(&w, &req).await, StatusCode::FORBIDDEN);
    exec(
        &w,
        "UPDATE users SET status='disabled' WHERE user_id=?",
        &[&user.user_id],
    )
    .await;
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM admin_password_resets WHERE user_id=?",
            &user.user_id
        )
        .await,
        0
    );
}

#[tokio::test]
async fn device_bound_single_use_reset_preserves_vault_and_mfa_and_revokes_sessions() {
    let w = world().await;
    let c = cast(&w).await;
    let user = &c.member;
    let id = &user.user_id;
    let vault = w.vault(user, &[]).await;
    enable_mfa(&w, id).await;
    exec(
        &w,
        "INSERT INTO account_vault_key_wraps VALUES(?,?,1,'old')",
        &[id, &vault],
    )
    .await;
    let _other = w.sign_in(id, &user.device_id, user.signing.clone()).await;
    let code = issue(&w, &c.root, user).await;
    let req = request_for(user, &code);
    let mut forged = req.clone();
    forged["reset"]["new_login_verifier"] = json!(password());
    assert_eq!(redeem(&w, &forged).await, StatusCode::UNAUTHORIZED);
    assert_eq!(
        redeem(&w, &request_for(&c.root, &code)).await,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(redeem(&w, &req).await, StatusCode::CONFLICT);
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM sessions WHERE user_id=? AND revoked_at IS NULL",
            id
        )
        .await,
        2
    );
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM account_vault_key_wraps WHERE user_id=?",
            id
        )
        .await,
        1
    );
    exec(&w,"INSERT INTO vault_key_envelopes(vault_id,epoch,recipient_user_id,recipient_device_id,envelope,envelope_signature,signer_device_id,membership_version) VALUES(?,1,?,?,'kept','signature',?,1)", &[&vault,id,&user.device_id,&user.device_id]).await;
    let (first, second) = tokio::join!(redeem(&w, &req), redeem(&w, &req));
    let mut codes = [first, second];
    codes.sort();
    assert_eq!(codes, [StatusCode::OK, StatusCode::UNAUTHORIZED]);
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM sessions WHERE user_id=? AND revoked_at IS NULL",
            id
        )
        .await,
        0
    );
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM account_vault_key_wraps WHERE user_id=?",
            id
        )
        .await,
        0
    );
    assert_eq!(count(&w,"SELECT COUNT(*) FROM vault_key_envelopes WHERE recipient_user_id=? AND envelope='kept'",id).await,1);
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM auth_mfa WHERE user_id=? AND enabled_at IS NOT NULL",
            id
        )
        .await,
        1
    );
    assert_eq!(count(&w,"SELECT COUNT(*) FROM audit_events WHERE actor_user_id=? AND action='auth.password_reset'",id).await,1);
    assert_eq!(count(&w,"SELECT COUNT(*) FROM audit_events WHERE actor_user_id=? AND action='admin.password_reset_issued'",&c.root.user_id).await,1);
    let hash: String = sqlx::query_scalar(
        "SELECT login_verifier_hash FROM auth_credentials WHERE user_id=? AND credential_version=2",
    )
    .bind(id)
    .fetch_one(&w.state.db)
    .await
    .unwrap();
    assert!(auth::check_password_hash(&password(), &hash).is_err());
    auth::check_password_hash(&wrong_password(), &hash).unwrap();
}

fn direct_body() -> Value {
    json!({
        "login_verifier":password(),
        "credentials": {
            "new_kdf": {"id":"argon2id13","version":1,"salt":URL_SAFE_NO_PAD.encode([8u8;16]),"mem_kib":65536,"iterations":3,"parallelism":1},
            "new_login_verifier": wrong_password(),
            "account_key_envelope":{"version":1,"nonce":URL_SAFE_NO_PAD.encode([4u8;24]),"ciphertext":URL_SAFE_NO_PAD.encode([5u8;48])}
        }
    })
}

fn signed_login(user: &Account, verifier: String) -> Value {
    let payload = json!({
        "protocol": "atermius-device-login-v1", "account_id": user.user_id,
        "device_id": user.device_id, "login_verifier":verifier,
    });
    json!({
        "username":"member@example.test","device_id":user.device_id,"login_verifier":verifier,
        "device_signature":URL_SAFE_NO_PAD.encode(user.signing.sign(&crate::jcs(&payload).unwrap()).to_bytes())
    })
}

#[tokio::test]
async fn direct_mode_replaces_codes_and_checks_admin_password_permissions_and_keys() {
    let mut w = world().await;
    let c = cast(&w).await;
    let user = &c.member;
    let path = route(user);
    let body = direct_body();
    assert_eq!(
        w.bearer(&c.root, Method::POST, &path, Some(body.clone()))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    let code = issue(&w, &c.admin, user).await;
    w.state.admin_direct_password_reset = true;
    let caps = crate::instance_capabilities::advertised(&w.state, false);
    assert!(!caps.contains(&"admin_password_reset_v1"));
    assert!(caps.contains(&"admin_set_password_v1"));
    assert_eq!(
        redeem(&w, &request_for(user, &code)).await,
        StatusCode::NOT_FOUND
    );
    let mut bad = body.clone();
    bad["login_verifier"] = json!(wrong_password());
    let mut malformed = body.clone();
    malformed["credentials"]["account_key_envelope"]["ciphertext"] = json!("bad");
    for (actor, target, request, expected) in [
        (
            &c.admin,
            user,
            json!({"login_verifier":password()}),
            StatusCode::BAD_REQUEST,
        ),
        (
            &c.admin,
            user,
            json!({"login_verifier":password(),"password":"plaintext"}),
            StatusCode::BAD_REQUEST,
        ),
        (&c.auditor, user, body.clone(), StatusCode::FORBIDDEN),
        (&c.admin, &c.root, body.clone(), StatusCode::FORBIDDEN),
        (&c.root, &c.root, body.clone(), StatusCode::CONFLICT),
        (&c.root, &c.disabled, body.clone(), StatusCode::NOT_FOUND),
        (&c.root, user, bad, StatusCode::UNAUTHORIZED),
        (&c.root, user, malformed, StatusCode::UNPROCESSABLE_ENTITY),
    ] {
        let (status, _) = w
            .bearer(actor, Method::POST, &route(target), Some(request))
            .await;
        assert_eq!(status, expected);
    }
    let vault = w.vault(user, &[]).await;
    let (status, denied) = w
        .bearer(&c.admin, Method::POST, &path, Some(body.clone()))
        .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(error_code(&denied), "RESET_DEVICE_REQUIRED");
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM sessions WHERE user_id=? AND revoked_at IS NULL",
            &user.user_id
        )
        .await,
        1
    );
    exec(&w,"INSERT INTO vault_key_envelopes(vault_id,epoch,recipient_user_id,recipient_device_id,envelope,envelope_signature,signer_device_id,membership_version) VALUES(?,1,?,?,'kept','signature',?,1)", &[&vault,&user.user_id,&user.device_id,&user.device_id]).await;
    enable_mfa(&w, &user.user_id).await;
    let (status, receipt) = w.bearer(&c.admin, Method::POST, &path, Some(body)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(receipt, json!({"account_id":user.user_id,"status":"reset"}));
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM admin_password_resets WHERE user_id=?",
            &user.user_id
        )
        .await,
        0
    );
    assert_eq!(count(&w,"SELECT COUNT(*) FROM vault_key_envelopes WHERE recipient_user_id=? AND envelope='kept'",&user.user_id).await,1);
    assert_eq!(count(&w,"SELECT COUNT(*) FROM audit_events WHERE actor_user_id=? AND action IN ('admin.password_set','auth.password_set_by_admin')",&c.admin.user_id).await,2);
    let (status, _, challenge) = w
        .call(
            Method::POST,
            "/api/v1/auth/login",
            Default::default(),
            Some(signed_login(user, wrong_password())),
        )
        .await;
    assert_eq!(status, StatusCode::ACCEPTED);
    assert_eq!(challenge["mfa_required"], true);
    assert!(challenge.get("access_token").is_none());
}

#[tokio::test]
async fn direct_password_signs_in_without_code_only_on_a_proven_device_until_changed() {
    let mut w = world().await;
    let c = cast(&w).await;
    w.state.admin_direct_password_reset = true;
    let u = &c.member;
    let path = route(u);
    let (status, _) = w
        .bearer(&c.root, Method::POST, &path, Some(direct_body()))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        w.bearer(u, Method::GET, "/api/v1/me", None).await.0,
        StatusCode::UNAUTHORIZED
    );
    let (status, _, _) = w
        .call(
            Method::POST,
            "/api/v1/auth/login",
            Default::default(),
            Some(signed_login(u, password())),
        )
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let mut unsigned = signed_login(u, wrong_password());
    unsigned.as_object_mut().unwrap().remove("device_signature");
    let mut forged = unsigned.clone();
    forged["device_signature"] =
        signed_login(&c.root, wrong_password())["device_signature"].clone();
    let new_device = json!({
        "username":"member@example.test","login_verifier":wrong_password(),
        "device":{"device_id":Uuid::new_v4().to_string(),"name":"New","signing_public_key":"a","encryption_public_key":"b","signature":"c"}
    });
    // The restriction belongs to this credential, not the current instance setting.
    w.state.admin_direct_password_reset = false;
    for (endpoint, body) in [
        ("login", unsigned),
        ("login", forged),
        ("password-device", new_device),
    ] {
        let (status, _, error) = w
            .call(
                Method::POST,
                &format!("/api/v1/auth/{endpoint}"),
                Default::default(),
                Some(body),
            )
            .await;
        assert_eq!(status, StatusCode::FORBIDDEN);
        assert_eq!(error_code(&error), "ADMIN_PASSWORD_DEVICE_REQUIRED");
    }
    assert_eq!(
        count(
            &w,
            "SELECT COUNT(*) FROM devices WHERE user_id=?",
            &u.user_id
        )
        .await,
        1
    );
    let (status, _, session) = w
        .call(
            Method::POST,
            "/api/v1/auth/login",
            Default::default(),
            Some(signed_login(u, wrong_password())),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    let mut headers = axum::http::HeaderMap::new();
    headers.insert(
        "authorization",
        format!("Bearer {}", session["access_token"].as_str().unwrap())
            .parse()
            .unwrap(),
    );
    let mut change = direct_body()["credentials"].clone();
    change["operation_id"] = json!(Uuid::new_v4().to_string());
    change["current_login_verifier"] = json!(wrong_password());
    change["new_login_verifier"] = json!(password());
    change["new_kdf"]["salt"] = json!(URL_SAFE_NO_PAD.encode([12u8; 16]));
    let (status, _, _) = w
        .call(
            Method::POST,
            "/api/v1/auth/password-change",
            headers,
            Some(change),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    let (status, _, _) = w
        .call(
            Method::POST,
            "/api/v1/auth/login",
            Default::default(),
            Some(json!({
                "username":"member@example.test","device_id":u.device_id,"login_verifier":password()
            })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
}
