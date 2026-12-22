use super::*;
use crate::cloud_tests::{Account, World};
use axum::http::Method;
use uuid::Uuid;

fn connection(host: &str, via: &str) -> Value {
    json!({"connection_id": Uuid::new_v4().to_string(), "host_id": host, "via": via,
        "started_at": Utc::now().to_rfc3339()})
}
fn path(vault: &str) -> String {
    format!("/api/v1/vaults/{vault}/host-activity")
}
fn mark(vault: &str, host: &str) -> String {
    format!("/api/v1/vaults/{vault}/hosts/{host}/maintenance")
}
fn in_hours(hours: i64) -> String {
    (Utc::now() + Duration::hours(hours)).to_rfc3339()
}
async fn run(world: &World, sql: &str, bind: &str) {
    sqlx::query(sql)
        .bind(bind)
        .execute(&world.state.db)
        .await
        .unwrap();
}
async fn reopen_gate(world: &World) {
    sqlx::query("UPDATE host_activity_limits SET last_put_at=0")
        .execute(&world.state.db)
        .await
        .unwrap();
}
const WINDOW: &str = "6d0f8f0e-3c1b-4c57-9a55-0f6f0a8a1c01";
async fn report(
    world: &World,
    account: &Account,
    vault: &str,
    connections: Vec<Value>,
) -> (StatusCode, Value) {
    report_from(world, account, vault, WINDOW, connections).await
}
async fn report_from(
    world: &World,
    account: &Account,
    vault: &str,
    window: &str,
    connections: Vec<Value>,
) -> (StatusCode, Value) {
    reopen_gate(world).await;
    world
        .bearer(
            account,
            Method::PUT,
            &path(vault),
            Some(json!({"client_id": window, "connections": connections})),
        )
        .await
}
async fn usage(world: &World, account: &Account, vault: &str) -> Vec<Value> {
    let (status, value) = world
        .bearer(account, Method::GET, &path(vault), None)
        .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(value["ttl_seconds"], 90);
    value["usage"].as_array().unwrap().clone()
}

#[tokio::test]
async fn host_activity_is_members_only_and_every_loss_of_access_hides_it() {
    let world = World::new().await;
    let owner = world.account("use-owner@example.test").await;
    let viewer = world.account("use-viewer@example.test").await;
    let stranger = world.account("use-stranger@example.test").await;
    let vault = world.vault(&owner, &[(&viewer, "viewer")]).await;
    let (host, _) = world.host(&vault).await;
    for (method, body) in [
        (Method::GET, None),
        (Method::PUT, Some(json!({"client_id": WINDOW, "connections": []}))),
    ] {
        let (status, _) = world.bearer(&stranger, method, &path(&vault), body).await;
        assert_eq!(status, StatusCode::NOT_FOUND);
    }

    // A viewer connects too, so a viewer reports.
    let entry = connection(&host, "direct");
    let (status, value) = report(&world, &viewer, &vault, vec![entry.clone()]).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(value["usage"][0]["this_device"], true);
    assert_eq!(value["maintenance"], json!([]));
    let seen = usage(&world, &owner, &vault).await;
    assert_eq!(seen.len(), 1);
    assert_eq!(seen[0]["this_device"], false);
    assert_eq!(seen[0]["user_id"], json!(viewer.user_id));
    assert_eq!(seen[0]["username"], "use-viewer@example.test");
    assert_eq!(seen[0]["device_name"], "cloud-test");
    assert_eq!(seen[0]["via"], "direct");
    let mut keys: Vec<&str> = seen[0].as_object().unwrap().keys().map(String::as_str).collect();
    keys.sort_unstable();
    assert_eq!(
        keys,
        ["device_name", "host_id", "started_at", "this_device", "user_id", "username", "via"]
    );

    // Too soon: refused and nothing changes. Clearing is never refused.
    sqlx::query("UPDATE host_activity_limits SET last_put_at=?")
        .bind(Utc::now().timestamp_millis() + 60_000)
        .execute(&world.state.db)
        .await
        .unwrap();
    let again = world
        .bearer(&viewer, Method::PUT, &path(&vault), Some(json!({"client_id": WINDOW, "connections": [entry]})))
        .await;
    assert_eq!(again.0, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(again.1["error"]["code"], "HOST_ACTIVITY_RATE_LIMITED");
    assert_eq!(usage(&world, &owner, &vault).await.len(), 1);
    let cleared = world
        .bearer(&viewer, Method::PUT, &path(&vault), Some(json!({"client_id": WINDOW, "connections": []})))
        .await;
    assert_eq!(cleared.0, StatusCode::OK);
    assert!(usage(&world, &owner, &vault).await.is_empty());

    // Each way of losing access hides the lease without waiting for it to end.
    for (hide, restore, bind) in [
        (
            "UPDATE host_activity SET expires_at=0 WHERE user_id=?",
            "UPDATE host_activity SET expires_at=9999999999 WHERE user_id=?",
            &viewer.user_id,
        ),
        (
            "UPDATE sessions SET revoked_at='2026-01-01T00:00:00Z' WHERE user_id=?",
            "UPDATE sessions SET revoked_at=NULL WHERE user_id=?",
            &viewer.user_id,
        ),
        (
            "UPDATE devices SET status='revoked' WHERE user_id=?",
            "UPDATE devices SET status='active' WHERE user_id=?",
            &viewer.user_id,
        ),
        (
            "UPDATE users SET status='disabled' WHERE user_id=?",
            "UPDATE users SET status='active' WHERE user_id=?",
            &viewer.user_id,
        ),
        (
            "INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) SELECT vault_id,user_id,'none',0 FROM vault_members WHERE user_id=?",
            "DELETE FROM cloud_member_restrictions WHERE user_id=?",
            &viewer.user_id,
        ),
        (
            "UPDATE vault_members SET state='revoked' WHERE user_id=?",
            "UPDATE vault_members SET state='active' WHERE user_id=?",
            &viewer.user_id,
        ),
    ] {
        report(&world, &viewer, &vault, vec![connection(&host, "server")]).await;
        assert_eq!(usage(&world, &owner, &vault).await.len(), 1);
        run(&world, hide, bind).await;
        assert!(usage(&world, &owner, &vault).await.is_empty(), "{hide}");
        if !hide.contains("expires_at") {
            let (status, _) = report(&world, &viewer, &vault, vec![connection(&host, "direct")]).await;
            assert_ne!(status, StatusCode::OK, "{hide}");
        }
        run(&world, restore, bind).await;
    }
    run(&world, "UPDATE host_activity SET expires_at=0 WHERE user_id=?", &viewer.user_id).await;
    cleanup(&world.state, Utc::now().timestamp() + 10).await.unwrap();
    let left: i64 = sqlx::query_scalar(
        "SELECT (SELECT COUNT(*) FROM host_activity)+(SELECT COUNT(*) FROM host_activity_limits)",
    )
    .fetch_one(&world.state.db)
    .await
    .unwrap();
    assert_eq!(left, 0);
    let audited: i64 = sqlx::query_scalar(
        "SELECT (SELECT COUNT(*) FROM cloud_audit_events)+(SELECT COUNT(*) FROM audit_events)",
    )
    .fetch_one(&world.state.db)
    .await
    .unwrap();
    assert_eq!(audited, 0, "usage is never audited");
    world.state.db.close().await;
}

#[tokio::test]
async fn host_activity_reports_are_bounded_and_carry_nothing_else() {
    let world = World::new().await;
    let owner = world.account("bounds@example.test").await;
    let vault = world.vault(&owner, &[]).await;
    let (host, _) = world.host(&vault).await;
    let good = connection(&host, "device");
    let mut named = good.clone();
    named["address"] = json!("192.0.2.1");
    let (status, _) = report(&world, &owner, &vault, vec![named]).await;
    assert!(status.is_client_error());
    for (field, bad) in [
        ("connection_id", "nope"),
        ("host_id", "db.example.test"),
        ("via", "ssh"),
        ("started_at", "yesterday"),
    ] {
        let mut entry = good.clone();
        entry[field] = json!(bad);
        let (status, value) = report(&world, &owner, &vault, vec![entry]).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{field} {value}");
    }
    let (status, _) = report(&world, &owner, &vault, vec![good.clone(), good.clone()]).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let many = (0..65).map(|_| connection(&host, "direct")).collect();
    let (status, _) = report(&world, &owner, &vault, many).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let full = (0..64).map(|_| connection(&host, "direct")).collect();
    let (status, _) = report(&world, &owner, &vault, full).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(usage(&world, &owner, &vault).await.len(), 64);
    let (status, _) = report_from(&world, &owner, &vault, "window-1", vec![good.clone()]).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    // A report replaces the window's previous one.
    let mut ahead = good.clone();
    ahead["started_at"] = json!(in_hours(5));
    let (_, value) = report(&world, &owner, &vault, vec![ahead]).await;
    assert_eq!(value["usage"].as_array().unwrap().len(), 1);
    let started = DateTime::parse_from_rfc3339(value["usage"][0]["started_at"].as_str().unwrap()).unwrap();
    assert!(started <= Utc::now());

    // Another window of the same login reports, and clears, only its own.
    let other = Uuid::new_v4().to_string();
    let (_, value) =
        report_from(&world, &owner, &vault, &other, vec![connection(&host, "server")]).await;
    assert_eq!(value["usage"].as_array().unwrap().len(), 2);
    let (_, value) = report_from(&world, &owner, &vault, &other, Vec::new()).await;
    assert_eq!(value["usage"].as_array().unwrap().len(), 1);
    assert_eq!(value["usage"][0]["via"], "device");

    // The seventeenth live window of one account in one Vault is refused,
    // whichever login it belongs to.
    for index in 0..16 {
        let window = Uuid::new_v4().to_string();
        let another = world
            .sign_in(&owner.user_id, &owner.device_id, owner.signing.clone())
            .await;
        let session = if index % 2 == 0 { &another } else { &owner };
        let (status, value) =
            report_from(&world, session, &vault, &window, vec![connection(&host, "direct")]).await;
        if index < 15 {
            assert_eq!(status, StatusCode::OK, "{index} {value}");
        } else {
            assert_eq!(status, StatusCode::CONFLICT);
            assert_eq!(value["error"]["code"], "HOST_ACTIVITY_LIMIT");
        }
    }
    world.state.db.close().await;
}

#[tokio::test]
async fn maintenance_needs_write_access_expires_and_is_audited_without_the_note() {
    let world = World::new().await;
    let owner = world.account("mark-owner@example.test").await;
    let editor = world.account("mark-editor@example.test").await;
    let viewer = world.account("mark-viewer@example.test").await;
    let stranger = world.account("mark-stranger@example.test").await;
    let vault = world
        .vault(&owner, &[(&editor, "editor"), (&viewer, "viewer")])
        .await;
    let (host, _) = world.host(&vault).await;
    let body = json!({"until": in_hours(2), "note_envelope": "sealed-note"});
    for (account, expected) in [
        (&viewer, StatusCode::FORBIDDEN),
        (&stranger, StatusCode::NOT_FOUND),
    ] {
        for (method, body) in [(Method::PUT, Some(body.clone())), (Method::DELETE, None)] {
            let (status, _) = world.bearer(account, method, &mark(&vault, &host), body).await;
            assert_eq!(status, expected);
        }
    }
    let (status, _) = world
        .bearer(&editor, Method::PUT, &mark(&vault, &Uuid::new_v4().to_string()), Some(body.clone()))
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    for bad in [
        json!({"until": in_hours(-1)}),
        json!({"until": in_hours(30 * 24 + 1)}),
        json!({"until": "soon"}),
        json!({"until": in_hours(1), "note_envelope": "x".repeat(2049)}),
    ] {
        let (status, _) = world.bearer(&editor, Method::PUT, &mark(&vault, &host), Some(bad)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
    }
    let (status, value) = world
        .bearer(&editor, Method::PUT, &mark(&vault, &host), Some(body))
        .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let (_, value) = world.bearer(&viewer, Method::GET, &path(&vault), None).await;
    let entry = &value["maintenance"][0];
    assert_eq!(entry["host_id"], json!(host));
    assert_eq!(entry["set_by"], "mark-editor@example.test");
    assert_eq!(entry["note_envelope"], "sealed-note");
    assert!(entry["set_at"].is_string() && entry["until"].is_string());

    // Runs out by itself; clearing an expired mark is not an event.
    sqlx::query("UPDATE host_maintenance SET until_epoch=1")
        .execute(&world.state.db)
        .await
        .unwrap();
    let (_, value) = world.bearer(&viewer, Method::GET, &path(&vault), None).await;
    assert_eq!(value["maintenance"], json!([]));
    world.bearer(&owner, Method::DELETE, &mark(&vault, &host), None).await;
    let (_, value) = world
        .bearer(&owner, Method::PUT, &mark(&vault, &host), Some(json!({"until": in_hours(1), "note_envelope": null})))
        .await;
    assert_eq!(value["maintenance"][0]["note_envelope"], Value::Null);
    let (status, value) = world.bearer(&editor, Method::DELETE, &mark(&vault, &host), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(value["maintenance"], json!([]));

    let events: Vec<(String, String, String)> = sqlx::query_as(
        "SELECT action,actor_user_id,detail FROM cloud_audit_events WHERE scope_type='vault' AND scope_id=? ORDER BY event_id",
    )
    .bind(&vault)
    .fetch_all(&world.state.db)
    .await
    .unwrap();
    let detail = format!("host_id={host}");
    assert_eq!(
        events,
        [
            ("host.maintenance_set".to_owned(), editor.user_id.clone(), detail.clone()),
            ("host.maintenance_set".to_owned(), owner.user_id.clone(), detail.clone()),
            ("host.maintenance_cleared".to_owned(), editor.user_id.clone(), detail),
        ]
    );
    world.state.db.close().await;
}

#[tokio::test]
async fn host_activity_switch_closes_the_routes_and_the_capability() {
    for on in [true, false] {
        let world = World::with(|config| config.host_activity_enabled = on).await;
        let owner = world.account("switch@example.test").await;
        let vault = world.vault(&owner, &[]).await;
        let (_, info) = world.bearer(&owner, Method::GET, "/api/v1/instance", None).await;
        assert_eq!(
            info["capabilities"].as_array().unwrap().contains(&json!("host_activity_v1")),
            on
        );
        let (status, value) = world.bearer(&owner, Method::GET, &path(&vault), None).await;
        if on {
            assert_eq!(status, StatusCode::OK);
        } else {
            assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
            assert_eq!(value["error"]["code"], "HOST_ACTIVITY_DISABLED");
        }
        world.state.db.close().await;
    }
    let host = Uuid::new_v4();
    for (method, path) in [
        (Method::GET, format!("/api/v1/vaults/{host}/host-activity")),
        (Method::PUT, format!("/api/v1/vaults/{host}/host-activity")),
        (Method::PUT, format!("/api/v1/vaults/{host}/hosts/{host}/maintenance")),
        (Method::DELETE, format!("/api/v1/vaults/{host}/hosts/{host}/maintenance")),
    ] {
        assert!(!crate::pg_sync_route_is_supported(&method, &path), "{path}");
    }
}
