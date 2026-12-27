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
