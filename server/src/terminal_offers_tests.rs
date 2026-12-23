use std::{net::SocketAddr, sync::Arc};

use axum::http::{HeaderValue, Method, header::ORIGIN as ORIGIN_HEADER};
use futures_util::{SinkExt, StreamExt};
use tokio_tungstenite::{
    connect_async,
    tungstenite::{Message as WsMessage, client::IntoClientRequest},
};

use super::*;
use crate::{
    Config,
    cloud_tests::{Account, ORIGIN, World},
};
use ed25519_dalek::Signer;

type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

struct Team {
    world: World,
    vault: String,
    record: String,
    host: Account,
    guest: Account,
    second: Account,
    viewer: Account,
    stranger: Account,
    addr: SocketAddr,
    server: tokio::task::JoinHandle<()>,
}

impl Drop for Team {
    fn drop(&mut self) {
        self.server.abort();
    }
}

fn switch_on(world: &mut World, on: bool) {
    world.state.config = Arc::new(Config {
        terminal_collaboration_enabled: on,
        ..(*world.state.config).clone()
    });
}

async fn team() -> Team {
    let mut world = World::new().await;
    switch_on(&mut world, true);
    let owner = world.account("offer-owner@example.test").await;
    let host = world.account("offer-host@example.test").await;
    let guest = world.account("offer-guest@example.test").await;
    let second = world.account("offer-second@example.test").await;
    let viewer = world.account("offer-viewer@example.test").await;
    let stranger = world.account("offer-stranger@example.test").await;
    let vault = world
        .vault(
            &owner,
            &[
                (&host, "editor"),
                (&guest, "editor"),
                (&second, "editor"),
                (&viewer, "viewer"),
            ],
        )
        .await;
    let (record, _) = world.host(&vault).await;
    let app = crate::router(world.state.clone()).await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        axum::serve(listener, app).await.unwrap();
    });
    Team {
        world,
        vault,
        record,
        host,
        guest,
        second,
        viewer,
        stranger,
        addr,
        server,
    }
}

fn after(seconds: i64) -> String {
    (Utc::now() + chrono::Duration::seconds(seconds)).to_rfc3339_opts(SecondsFormat::Secs, true)
}

fn text(value: &Value, key: &str) -> String {
    value[key]
        .as_str()
        .unwrap_or_else(|| panic!("no {key} in {value}"))
        .to_owned()
}

fn code(answer: &(StatusCode, Value)) -> (StatusCode, &str) {
    (answer.0, answer.1["error"]["code"].as_str().unwrap_or(""))
}

fn keybox(t: &Team, session: &str, expires_at: &str, guest: &Account, secret: u8) -> Value {
    let mut keybox = Keybox {
        format: "atermius-terminal-keybox-v1".into(),
        session_id: session.into(),
        vault_id: t.vault.clone(),
        membership_version: 1,
        host_user_id: t.host.user_id.clone(),
        host_device_id: t.host.device_id.clone(),
        observer_user_id: guest.user_id.clone(),
        observer_device_id: guest.device_id.clone(),
        role: "observer".into(),
        epoch: 1,
        expires_at: expires_at.into(),
        sealed_secret: URL_SAFE_NO_PAD.encode([secret; 80]),
        signature: String::new(),
    };
    let signature = t
        .host
        .signing
        .sign(&jcs(&unsigned_keybox(&keybox)).unwrap());
    keybox.signature = URL_SAFE_NO_PAD.encode(signature.to_bytes());
    serde_json::to_value(keybox).unwrap()
}

fn output(t: &Team, session: &str, guest: &Account, sequence: u64) -> Value {
    let mut frame = TerminalFrame {
        format: "atermius-terminal-frame-v1".into(),
        session_id: session.into(),
        vault_id: t.vault.clone(),
        membership_version: 1,
        host_user_id: t.host.user_id.clone(),
        host_device_id: t.host.device_id.clone(),
        recipient_user_id: guest.user_id.clone(),
        recipient_device_id: guest.device_id.clone(),
        role: "observer".into(),
        epoch: 1,
        sequence,
        kind: "output".into(),
        nonce: URL_SAFE_NO_PAD.encode([1; 24]),
        ciphertext: URL_SAFE_NO_PAD.encode([2; 32]),
        signature: String::new(),
    };
    let unsigned = UnsignedFrame {
        format: &frame.format,
        session_id: &frame.session_id,
        vault_id: &frame.vault_id,
        membership_version: 1,
        host_user_id: &frame.host_user_id,
        host_device_id: &frame.host_device_id,
        recipient_user_id: &frame.recipient_user_id,
        recipient_device_id: &frame.recipient_device_id,
        role: &frame.role,
        epoch: 1,
        sequence,
        kind: &frame.kind,
        nonce: &frame.nonce,
        ciphertext: &frame.ciphertext,
    };
    let signature = t.host.signing.sign(&jcs(&unsigned).unwrap());
    frame.signature = URL_SAFE_NO_PAD.encode(signature.to_bytes());
    json!({"type": "frame", "frame": frame})
}

fn input(
    t: &Team,
    session: &str,
    guest: &Account,
    lease: &str,
    epoch: i64,
    sequence: u64,
) -> Value {
    let mut frame = TerminalInputFrame {
        format: "atermius-terminal-input-frame-v2".into(),
        session_id: session.into(),
        vault_id: t.vault.clone(),
        membership_version: 1,
        host_user_id: t.host.user_id.clone(),
        host_device_id: t.host.device_id.clone(),
        controller_user_id: guest.user_id.clone(),
        controller_device_id: guest.device_id.clone(),
        lease_id: lease.into(),
        control_epoch: epoch,
        sequence,
        nonce: URL_SAFE_NO_PAD.encode([3; 24]),
        ciphertext: URL_SAFE_NO_PAD.encode([4; 32]),
        signature: String::new(),
    };
    let unsigned = UnsignedInputFrame {
        format: &frame.format,
        session_id: &frame.session_id,
        vault_id: &frame.vault_id,
        membership_version: 1,
        host_user_id: &frame.host_user_id,
        host_device_id: &frame.host_device_id,
        controller_user_id: &frame.controller_user_id,
        controller_device_id: &frame.controller_device_id,
        lease_id: &frame.lease_id,
        control_epoch: epoch,
        sequence,
        nonce: &frame.nonce,
        ciphertext: &frame.ciphertext,
    };
    let signature = guest.signing.sign(&jcs(&unsigned).unwrap());
    frame.signature = URL_SAFE_NO_PAD.encode(signature.to_bytes());
    json!({"type": "input", "frame": frame})
}

impl Team {
    async fn call(
        &self,
        account: &Account,
        method: Method,
        suffix: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let path = format!("/api/v1/vaults/{}/{suffix}", self.vault);
        self.world.bearer(account, method, &path, body).await
    }

    fn session(&self, id: &str) -> Value {
        json!({"session_id": id, "host_id": self.record, "started_at": after(-5),
            "columns": 120, "rows": 40})
    }

    async fn offer(
        &self,
        account: &Account,
        client: &str,
        sessions: &[&str],
    ) -> (StatusCode, Value) {
        let sessions: Vec<Value> = sessions.iter().map(|id| self.session(id)).collect();
        self.call(
            account,
            Method::PUT,
            "terminal-offers",
            Some(json!({"client_id": client, "sessions": sessions})),
        )
        .await
    }

    /// The host offers one new session.
    async fn offered(&self) -> (String, String) {
        let session = Uuid::new_v4().to_string();
        let client = Uuid::new_v4().to_string();
        let (status, value) = self.offer(&self.host, &client, &[&session]).await;
        assert_eq!(status, StatusCode::OK, "{value}");
        (session, client)
    }

    async fn ask(&self, account: &Account, session: &str) -> (StatusCode, Value) {
        let suffix = format!("terminal-offers/{session}/join-requests");
        self.call(account, Method::POST, &suffix, None).await
    }

    async fn asked(&self, account: &Account, session: &str) -> String {
        let (status, value) = self.ask(account, session).await;
        assert_eq!(status, StatusCode::OK, "{value}");
        text(&value, "request_id")
    }

    async fn request(
        &self,
        account: &Account,
        method: Method,
        session: &str,
        request: &str,
        tail: &str,
    ) -> (StatusCode, Value) {
        let suffix = format!("terminal-offers/{session}/join-requests/{request}{tail}");
        self.call(account, method, &suffix, None).await
    }

    async fn status(&self, account: &Account, session: &str, request: &str) -> String {
        let (status, value) = self
            .request(account, Method::GET, session, request, "")
            .await;
        assert_eq!(status, StatusCode::OK, "{value}");
        text(&value, "status")
    }

    fn create_body(
        &self,
        session: &str,
        expires_at: &str,
        guest: &Account,
        request: &str,
    ) -> Value {
        json!({"protocol_version": 3, "session_id": session, "expires_at": expires_at,
            "observers": [{"user_id": guest.user_id, "device_id": guest.device_id,
                "keybox": keybox(self, session, expires_at, guest, 7),
                "join_request_id": request}]})
    }

    async fn create(
        &self,
        session: &str,
        expires_at: &str,
        guest: &Account,
        request: &str,
    ) -> (StatusCode, Value) {
        let body = self.create_body(session, expires_at, guest, request);
        self.call(&self.host, Method::POST, "terminal-sessions", Some(body))
            .await
    }

    fn further_body(
        &self,
        session: &str,
        expires_at: &str,
        guest: &Account,
        request: &str,
    ) -> Value {
        json!({"user_id": guest.user_id, "device_id": guest.device_id,
            "keybox": keybox(self, session, expires_at, guest, 8), "join_request_id": request})
    }

    async fn further(
        &self,
        session: &str,
        expires_at: &str,
        guest: &Account,
        request: &str,
    ) -> (StatusCode, Value) {
        let body = self.further_body(session, expires_at, guest, request);
        let suffix = format!("terminal-sessions/{session}/observers");
        self.call(&self.host, Method::POST, &suffix, Some(body))
            .await
    }

    async fn open(&self, ticket: &str) -> Ws {
        let mut request = format!("ws://{}/collaboration/v1/connect", self.addr)
            .into_client_request()
            .unwrap();
        request
            .headers_mut()
            .insert(ORIGIN_HEADER, HeaderValue::from_static(ORIGIN));
        let (mut ws, _) = connect_async(request).await.unwrap();
        say(&mut ws, json!({"type": "authenticate", "ticket": ticket})).await;
        assert_eq!(next(&mut ws).await["type"], "authenticated");
        ws
    }

    async fn observe(&self, guest: &Account, session: &str) -> Ws {
        let suffix = format!("terminal-sessions/{session}/ticket");
        let (status, value) = self.call(guest, Method::POST, &suffix, None).await;
        assert_eq!(status, StatusCode::OK, "{value}");
        self.open(&text(&value, "ticket")).await
    }

    /// Offered, asked, approved with a new room, host and first guest connected.
    async fn joined(&self) -> (String, String, Ws, Ws) {
        let (session, _) = self.offered().await;
        let request = self.asked(&self.guest, &session).await;
        let expires_at = after(3 * 60 * 60);
        let (status, value) = self
            .create(&session, &expires_at, &self.guest, &request)
            .await;
        assert_eq!(status, StatusCode::OK, "{value}");
        let mut host = self.open(&text(&value, "host_ticket")).await;
        assert_eq!(people(&next(&mut host).await).len(), 1);
        let mut guest = self.observe(&self.guest, &session).await;
        until(&mut host, |f| people(f).len() == 2).await;
        until(&mut guest, |f| people(f).len() == 2).await;
        (session, expires_at, host, guest)
    }

    async fn grant(
        &self,
        session: &str,
        guest: &Account,
        epoch: i64,
        seconds: i64,
    ) -> (String, (StatusCode, Value)) {
        let lease = Uuid::new_v4().to_string();
        let expires_at = after(seconds);
        let mut keybox = ControlKeybox {
            format: "atermius-terminal-control-keybox-v2".into(),
            session_id: session.into(),
            vault_id: self.vault.clone(),
            membership_version: 1,
            host_user_id: self.host.user_id.clone(),
            host_device_id: self.host.device_id.clone(),
            controller_user_id: guest.user_id.clone(),
            controller_device_id: guest.device_id.clone(),
            lease_id: lease.clone(),
            control_epoch: epoch,
            purpose: "input".into(),
            expires_at: expires_at.clone(),
            sealed_secret: URL_SAFE_NO_PAD.encode([9; 80]),
            signature: String::new(),
        };
        let signature = self
            .host
            .signing
            .sign(&jcs(&unsigned_control_keybox(&keybox)).unwrap());
        keybox.signature = URL_SAFE_NO_PAD.encode(signature.to_bytes());
        let body = json!({"controller_user_id": guest.user_id,
            "controller_device_id": guest.device_id, "lease_id": lease,
            "control_epoch": epoch, "expires_at": expires_at, "keybox": keybox});
        let suffix = format!("terminal-sessions/{session}/controller-lease");
        let answer = self
            .call(&self.host, Method::POST, &suffix, Some(body))
            .await;
        (lease, answer)
    }

    async fn controller(&self, guest: &Account, session: &str) -> Ws {
        let suffix = format!("terminal-sessions/{session}/controller-lease/ticket");
        let (status, value) = self.call(guest, Method::POST, &suffix, None).await;
        assert_eq!(status, StatusCode::OK, "{value}");
        self.open(&text(&value, "ticket")).await
    }

    async fn control(
        &self,
        account: &Account,
        method: Method,
        session: &str,
        tail: &str,
    ) -> (StatusCode, Value) {
        let suffix = format!("terminal-sessions/{session}/control-requests{tail}");
        self.call(account, method, &suffix, None).await
    }

    async fn sql(&self, sql: &str, value: &str) {
        sqlx::query(sql)
            .bind(value)
            .execute(&self.world.state.db)
            .await
            .unwrap();
    }

    async fn audit(&self) -> Vec<(String, Option<String>, Option<String>)> {
        sqlx::query_as(
            "SELECT action,actor_user_id,detail FROM cloud_audit_events WHERE scope_id=? ORDER BY event_id",
        )
        .bind(&self.vault)
        .fetch_all(&self.world.state.db)
        .await
        .unwrap()
    }

    async fn audited(&self, action: &str, actor: Option<&Account>, target: &Account) {
        let wanted = (
            format!("terminal_session.{action}"),
            actor.map(|a| a.user_id.clone()),
            Some(format!("user_id={}", target.user_id)),
        );
        timeout(Duration::from_secs(5), async {
            while !self.audit().await.contains(&wanted) {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .unwrap_or_else(|_| panic!("no audit {wanted:?}"));
    }

    fn registry<R>(&self, change: impl FnOnce(&mut Registry) -> R) -> R {
        change(&mut self.world.state.collaboration.inner.lock().unwrap())
    }
}

async fn say(ws: &mut Ws, value: Value) {
    ws.send(WsMessage::Text(value.to_string().into()))
        .await
        .unwrap();
}

async fn next(ws: &mut Ws) -> Value {
    timeout(Duration::from_secs(8), async {
        loop {
            match ws.next().await.unwrap().unwrap() {
                WsMessage::Text(text) if text.as_str() == ALIVE_FRAME => {}
                WsMessage::Text(text) => return serde_json::from_str(&text).unwrap(),
                WsMessage::Ping(data) => ws.send(WsMessage::Pong(data)).await.unwrap(),
                other => panic!("unexpected message: {other:?}"),
            }
        }
    })
    .await
    .expect("no message arrived")
}

async fn until(ws: &mut Ws, wanted: impl Fn(&Value) -> bool) -> Value {
    timeout(Duration::from_secs(8), async {
        loop {
            let value = next(ws).await;
            if wanted(&value) {
                return value;
            }
        }
    })
    .await
    .expect("expected message did not arrive")
}

/// The close code and reason, after whatever was still queued.
async fn closed(ws: &mut Ws) -> (u16, String) {
    timeout(Duration::from_secs(8), async {
        loop {
            match ws.next().await {
                Some(Ok(WsMessage::Close(Some(frame)))) => {
                    return (u16::from(frame.code), frame.reason.to_string());
                }
                Some(Ok(_)) => {}
                other => panic!("closed without a frame: {other:?}"),
            }
        }
    })
    .await
    .expect("socket stayed open")
}

fn people(value: &Value) -> Vec<Value> {
    if value["type"] != "roster" {
        return Vec::new();
    }
    value["participants"].as_array().unwrap().clone()
}

fn person(value: &Value, account: &Account) -> Option<Value> {
    people(value)
        .into_iter()
        .find(|p| p["user_id"] == json!(account.user_id))
}

fn of_type<'a>(kind: &'a str) -> impl Fn(&Value) -> bool + 'a {
    move |value| value["type"] == kind
}

#[tokio::test]
async fn a_colleague_asks_watches_types_and_everything_ends_with_the_host() {
    let t = team().await;
    // Notification sockets: the offering login is woken, another one is not.
    let mut host_news = notifications(&t, &t.host).await;
    let mut other_news = notifications(&t, &t.second).await;
    let (session, client) = t.offered().await;

    let (status, value) = t.call(&t.guest, Method::GET, "terminal-offers", None).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let listed = &value["sessions"][0];
    assert_eq!(listed["session_id"], json!(session));
    assert_eq!(listed["host_id"], json!(t.record));
    assert_eq!(listed["starter_username"], "offer-host@example.test");
    assert_eq!(
        (listed["columns"].as_u64(), listed["rows"].as_u64()),
        (Some(120), Some(40))
    );
    assert_eq!(listed["participants"], 1);
    assert_eq!(
        listed.as_object().unwrap().len(),
        7,
        "nothing else is shown: {listed}"
    );
    let (_, own) = t.call(&t.host, Method::GET, "terminal-offers", None).await;
    assert_eq!(
        own["sessions"],
        json!([]),
        "one's own sessions are not listed"
    );

    let request = t.asked(&t.guest, &session).await;
    assert_eq!(
        until(&mut host_news, of_type("terminal_join")).await,
        json!({"type": "terminal_join"})
    );
    assert_eq!(t.status(&t.guest, &session, &request).await, "pending");
    let (_, value) = t.offer(&t.host, &client, &[&session]).await;
    let waiting = &value["requests"][0];
    assert_eq!(waiting["request_id"], json!(request));
    assert_eq!(waiting["session_id"], json!(session));
    assert_eq!(waiting["user_id"], json!(t.guest.user_id));
    assert_eq!(waiting["device_id"], json!(t.guest.device_id));
    assert_eq!(waiting["username"], "offer-guest@example.test");
    assert_eq!(waiting["device_name"], "cloud-test");
    assert_eq!(waiting["can_write"], true);
    assert!(waiting["expires_at"].is_string() && value["expires_at"].is_string());

    let expires_at = after(12 * 60 * 60 - 5);
    let (status, value) = t.create(&session, &expires_at, &t.guest, &request).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(t.status(&t.guest, &session, &request).await, "approved");
    t.audited("join_approved", Some(&t.host), &t.guest).await;
    let mut host = t.open(&text(&value, "host_ticket")).await;
    let first = next(&mut host).await;
    assert_eq!(
        first,
        json!({"type": "roster", "participants": [{"user_id": t.host.user_id,
            "username": "offer-host@example.test", "role": "starter", "can_write": true,
            "controller": true}]})
    );
    let mut guest = t.observe(&t.guest, &session).await;
    let joined = until(&mut guest, of_type("roster")).await;
    assert_eq!(
        person(&joined, &t.guest).unwrap(),
        json!({"user_id": t.guest.user_id, "username": "offer-guest@example.test",
            "role": "guest", "can_write": true, "controller": false})
    );
    until(&mut host, |f| people(f).len() == 2).await;
    say(&mut host, output(&t, &session, &t.guest, 1)).await;
    until(&mut guest, of_type("frame")).await;

    // A second guest through the running room.
    let request = t.asked(&t.second, &session).await;
    let (status, value) = t.further(&session, &expires_at, &t.second, &request).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(
        value,
        json!({"session_id": session, "expires_at": expires_at})
    );
    let again = t.further(&session, &expires_at, &t.second, &request).await;
    assert_eq!(again.0, StatusCode::OK, "a lost answer can be sent again");
    let mut second = t.observe(&t.second, &session).await;
    let three = until(&mut host, |f| people(f).len() == 3).await;
    assert_eq!(person(&three, &t.second).unwrap()["role"], "guest");
    until(&mut guest, |f| people(f).len() == 3).await;
    until(&mut second, |f| people(f).len() == 3).await;
    let (_, value) = t
        .call(&t.viewer, Method::GET, "terminal-offers", None)
        .await;
    assert_eq!(value["sessions"][0]["participants"], 3);

    // Control: request, lease, input.
    let (status, value) = t.control(&t.guest, Method::POST, &session, "").await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let asked = text(&value, "request_id");
    let (_, value) = t.control(&t.guest, Method::POST, &session, "").await;
    assert_eq!(value["request_id"], json!(asked), "one per person");
    let seen = until(&mut host, of_type("control_request")).await;
    assert_eq!(seen["request_id"], json!(asked));
    assert_eq!(seen["user_id"], json!(t.guest.user_id));
    assert_eq!(seen["device_id"], json!(t.guest.device_id));
    assert_eq!(seen["username"], "offer-guest@example.test");
    assert!(seen["expires_at"].is_string());
    // A lease may last as long as a v3 room.
    let (lease, (status, value)) = t.grant(&session, &t.guest, 1, 2 * 60 * 60).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    until(&mut guest, of_type("controller_lease_granted")).await;
    let ended = until(&mut guest, of_type("control_request_ended")).await;
    assert_eq!(
        ended,
        json!({"type": "control_request_ended", "request_id": asked, "reason": "granted"})
    );
    until(&mut guest, |f| {
        person(f, &t.guest).is_some_and(|p| p["controller"] == true)
    })
    .await;
    let holding = until(&mut second, |f| {
        person(f, &t.guest).is_some_and(|p| p["controller"] == true)
    })
    .await;
    assert_eq!(person(&holding, &t.host).unwrap()["controller"], false);
    t.audited("control_changed", Some(&t.host), &t.guest).await;
    let mut keys = t.controller(&t.guest, &session).await;
    say(&mut keys, input(&t, &session, &t.guest, &lease, 1, 1)).await;
    let arrived = until(&mut host, of_type("input")).await;
    assert_eq!(
        arrived["frame"]["controller_user_id"],
        json!(t.guest.user_id)
    );

    // Lowered to viewer: the lease ends, watching goes on.
    t.sql(
        "UPDATE vault_members SET role='viewer' WHERE user_id=?",
        &t.guest.user_id,
    )
    .await;
    assert_eq!(closed(&mut keys).await, (4003, "CONTROL_REVOKED".into()));
    let ended = until(&mut host, of_type("controller_lease_ended")).await;
    assert_eq!(ended["reason"], "revoked");
    until(&mut host, |f| {
        person(f, &t.guest).is_some_and(|p| p["can_write"] == false && p["controller"] == false)
    })
    .await;
    t.audited("control_changed", None, &t.host).await;
    assert_eq!(
        t.control(&t.guest, Method::POST, &session, "").await.0,
        StatusCode::FORBIDDEN
    );
    let (_, answer) = t.grant(&session, &t.guest, 2, 60).await;
    assert_eq!(code(&answer), (StatusCode::FORBIDDEN, "VAULT_READ_ONLY"));

    // Removed from the Vault: only that guest goes.
    t.sql(
        "INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) SELECT vault_id,user_id,'none',0 FROM vault_members WHERE user_id=?",
        &t.second.user_id,
    )
    .await;
    assert_eq!(closed(&mut second).await, (4003, "REMOVED".into()));
    until(&mut host, |f| {
        !people(f).is_empty() && person(f, &t.second).is_none()
    })
    .await;
    t.audited("removed", None, &t.second).await;
    // What the host still sends to them is dropped, not a protocol error.
    say(&mut host, output(&t, &session, &t.second, 1)).await;
    say(&mut host, output(&t, &session, &t.guest, 2)).await;
    until(&mut guest, of_type("frame")).await;

    drop(host);
    assert_eq!(closed(&mut guest).await, (1000, "SESSION_ENDED".into()));
    t.audited("left", Some(&t.guest), &t.guest).await;
    assert!(t.registry(|r| r.rooms.is_empty() && r.shared.is_empty()));
    // Nothing but the v3 audit lines ever reaches the database.
    let lines = t.audit().await;
    assert!(
        lines
            .iter()
            .all(|(action, ..)| action.starts_with("terminal_session.")),
        "{lines:?}"
    );
    assert!(
        !other_news_arrived(&mut other_news).await,
        "a login without an offer is never told"
    );
    drop(host_news.close(None).await);
}

async fn notifications(t: &Team, account: &Account) -> Ws {
    let (status, value) = t
        .world
        .bearer(account, Method::POST, "/api/v1/notifications/tickets", None)
        .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let mut request = format!("ws://{}/api/v1/notifications", t.addr)
        .into_client_request()
        .unwrap();
    request
        .headers_mut()
        .insert(ORIGIN_HEADER, HeaderValue::from_static(ORIGIN));
    let (mut ws, _) = connect_async(request).await.unwrap();
    say(
        &mut ws,
        json!({"type": "authenticate", "ticket": value["ticket"]}),
    )
    .await;
    assert_eq!(next(&mut ws).await["type"], "ready");
    ws
}

async fn other_news_arrived(ws: &mut Ws) -> bool {
    timeout(Duration::from_millis(300), async {
        while next(ws).await["type"] != "terminal_join" {}
    })
    .await
    .is_ok()
}

#[tokio::test]
async fn control_requests_are_withdrawn_denied_and_expire() {
    let t = team().await;
    let (session, _, mut host, mut guest) = t.joined().await;
    let ask = || t.control(&t.guest, Method::POST, &session, "");

    let request = text(&ask().await.1, "request_id");
    until(&mut host, of_type("control_request")).await;
    // Only the requester withdraws, only the host denies.
    for account in [&t.second, &t.host] {
        let tail = format!("/{request}");
        assert_eq!(
            t.control(account, Method::DELETE, &session, &tail).await.0,
            StatusCode::NOT_FOUND
        );
    }
    let deny = format!("/{request}/deny");
    assert_eq!(
        t.control(&t.guest, Method::POST, &session, &deny).await.0,
        StatusCode::NOT_FOUND
    );
    let answer = t.control(&t.host, Method::POST, &session, &deny).await;
    assert_eq!(answer, (StatusCode::OK, json!({"denied": true})));
    let ended = until(&mut guest, of_type("control_request_ended")).await;
    assert_eq!(ended["reason"], "denied");
    let answer = t.control(&t.host, Method::POST, &session, &deny).await;
    assert_eq!(answer, (StatusCode::OK, json!({"denied": false})));

    let request = text(&ask().await.1, "request_id");
    let next_for_host = until(&mut host, of_type("control_request")).await;
    assert_eq!(
        next_for_host["request_id"],
        json!(request),
        "no event for a denial the host gave"
    );
    let tail = format!("/{request}");
    assert_eq!(
        t.control(&t.guest, Method::DELETE, &session, &tail).await.0,
        StatusCode::OK
    );
    assert_eq!(
        t.control(&t.guest, Method::DELETE, &session, &tail).await.0,
        StatusCode::NOT_FOUND
    );
    for ws in [&mut host, &mut guest] {
        assert_eq!(
            until(ws, of_type("control_request_ended")).await["reason"],
            "withdrawn"
        );
    }

    let request = text(&ask().await.1, "request_id");
    until(&mut host, of_type("control_request")).await;
    t.registry(|r| {
        let shared = r.shared.get_mut(&session).unwrap();
        shared.control_requests.get_mut(&request).unwrap().expires = Instant::now();
    });
    t.world
        .state
        .collaboration
        .expire_control_request(&session, &request);
    for ws in [&mut host, &mut guest] {
        assert_eq!(
            until(ws, of_type("control_request_ended")).await["reason"],
            "expired"
        );
    }

    // The holder cannot ask; the host takes it back with the existing route.
    let (_, (status, _)) = t.grant(&session, &t.guest, 1, 600).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        code(&ask().await),
        (StatusCode::CONFLICT, "TERMINAL_CONTROLLER_LEASE_ACTIVE")
    );
    let suffix = format!("terminal-sessions/{session}/controller-lease");
    assert_eq!(
        t.call(&t.host, Method::DELETE, &suffix, None).await.0,
        StatusCode::OK
    );
    until(&mut host, |f| {
        person(f, &t.host).is_some_and(|p| p["controller"] == true)
    })
    .await;
    t.audited("control_changed", Some(&t.host), &t.host).await;

    // A guest whose socket is gone cannot ask, and their request goes.
    let request = text(&ask().await.1, "request_id");
    until(&mut host, of_type("control_request")).await;
    drop(guest);
    let ended = until(&mut host, of_type("control_request_ended")).await;
    assert_eq!(
        (ended["request_id"].clone(), ended["reason"].clone()),
        (json!(request), json!("withdrawn"))
    );
    assert_eq!(
        code(&ask().await),
        (StatusCode::CONFLICT, "TERMINAL_OBSERVER_NOT_CONNECTED")
    );
    let other = t.control(&t.second, Method::POST, &session, "").await;
    assert_eq!(other.0, StatusCode::NOT_FOUND, "not approved");
}

#[tokio::test]
async fn joining_needs_membership_and_the_hosts_live_consent() {
    let t = team().await;
    let (session, client) = t.offered().await;
    let unknown = Uuid::new_v4().to_string();

    assert_eq!(t.ask(&t.stranger, &session).await.0, StatusCode::NOT_FOUND);
    assert_eq!(
        t.ask(&t.host, &session).await.0,
        StatusCode::NOT_FOUND,
        "not one's own"
    );
    assert_eq!(t.ask(&t.guest, &unknown).await.0, StatusCode::NOT_FOUND);
    let listing = t
        .call(&t.stranger, Method::GET, "terminal-offers", None)
        .await;
    assert_eq!(listing.0, StatusCode::NOT_FOUND);
    let answer = t.offer(&t.viewer, &client, &[&unknown]).await;
    assert_eq!(code(&answer), (StatusCode::FORBIDDEN, "VAULT_READ_ONLY"));
    assert_eq!(
        t.offer(&t.stranger, &client, &[&unknown]).await.0,
        StatusCode::NOT_FOUND
    );
    let answer = t.offer(&t.second, &client, &[&session]).await;
    assert_eq!(
        code(&answer),
        (StatusCode::CONFLICT, "TERMINAL_SESSION_EXISTS")
    );
    let (status, _, _) = t
        .world
        .call(
            Method::GET,
            &format!("/api/v1/vaults/{}/terminal-offers", t.vault),
            Default::default(),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    // Another Vault does not know the session.
    let elsewhere = t.world.vault(&t.guest, &[]).await;
    let path = format!("/api/v1/vaults/{elsewhere}/terminal-offers/{session}/join-requests");
    assert_eq!(
        t.world.bearer(&t.guest, Method::POST, &path, None).await.0,
        StatusCode::NOT_FOUND
    );

    // A viewer may ask to watch.
    let watching = t.asked(&t.viewer, &session).await;
    let (_, value) = t.offer(&t.host, &client, &[&session]).await;
    assert_eq!(value["requests"][0]["can_write"], false);
    assert_eq!(
        t.request(&t.viewer, Method::DELETE, &session, &watching, "")
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        t.request(&t.viewer, Method::DELETE, &session, &watching, "")
            .await
            .0,
        StatusCode::NOT_FOUND
    );

    let request = t.asked(&t.guest, &session).await;
    assert_eq!(t.asked(&t.guest, &session).await, request, "one per person");
    for (account, method, tail) in [
        (&t.second, Method::GET, ""),
        (&t.second, Method::DELETE, ""),
        (&t.second, Method::POST, "/deny"),
        (&t.guest, Method::POST, "/deny"),
    ] {
        let answer = t.request(account, method, &session, &request, tail).await;
        assert_eq!(answer.0, StatusCode::NOT_FOUND);
    }

    let expires_at = after(600);
    let body = t.create_body(&session, &expires_at, &t.guest, &request);
    // Not somebody else's offer, not another person's request, no request at all.
    let answer = t
        .call(
            &t.second,
            Method::POST,
            "terminal-sessions",
            Some(body.clone()),
        )
        .await;
    assert_eq!(
        code(&answer),
        (StatusCode::CONFLICT, "TERMINAL_JOIN_REQUEST_UNAVAILABLE")
    );
    for (guest, request) in [(&t.second, request.as_str()), (&t.guest, unknown.as_str())] {
        let answer = t.create(&session, &expires_at, guest, request).await;
        assert_eq!(
            code(&answer),
            (StatusCode::CONFLICT, "TERMINAL_JOIN_REQUEST_UNAVAILABLE")
        );
    }
    let mut bare = body.clone();
    bare["observers"][0]
        .as_object_mut()
        .unwrap()
        .remove("join_request_id");
    let answer = t
        .call(
            &t.host,
            Method::POST,
            "terminal-sessions",
            Some(bare.clone()),
        )
        .await;
    assert_eq!(answer.0, StatusCode::UNPROCESSABLE_ENTITY);
    bare["protocol_version"] = json!(1);
    bare["observers"][0]["join_request_id"] = json!(request);
    let answer = t
        .call(&t.host, Method::POST, "terminal-sessions", Some(bare))
        .await;
    assert_eq!(
        answer.0,
        StatusCode::UNPROCESSABLE_ENTITY,
        "v1 knows no such field"
    );
    let mut two = body.clone();
    two["observers"] = json!([body["observers"][0], body["observers"][0]]);
    let answer = t
        .call(&t.host, Method::POST, "terminal-sessions", Some(two))
        .await;
    assert_eq!(
        code(&answer),
        (StatusCode::UNPROCESSABLE_ENTITY, "INVALID_ENVELOPE")
    );
    let answer = t
        .create(&session, &after(13 * 60 * 60), &t.guest, &request)
        .await;
    assert_eq!(
        code(&answer),
        (StatusCode::BAD_REQUEST, "INVALID_TERMINAL_SESSION_EXPIRY")
    );
    // Nobody else may squat the offered id with an ordinary room.
    let mut squat = t.create_body(&session, &expires_at, &t.guest, &request);
    squat["protocol_version"] = json!(1);
    squat["observers"][0]
        .as_object_mut()
        .unwrap()
        .remove("join_request_id");
    let mut mine = squat["observers"][0]["keybox"].clone();
    mine["host_user_id"] = json!(t.second.user_id);
    mine["host_device_id"] = json!(t.second.device_id);
    let mut mine: Keybox = serde_json::from_value(mine).unwrap();
    mine.signature = URL_SAFE_NO_PAD.encode(
        t.second
            .signing
            .sign(&jcs(&unsigned_keybox(&mine)).unwrap())
            .to_bytes(),
    );
    squat["observers"][0]["keybox"] = serde_json::to_value(mine).unwrap();
    let answer = t
        .call(&t.second, Method::POST, "terminal-sessions", Some(squat))
        .await;
    assert_eq!(
        code(&answer),
        (StatusCode::CONFLICT, "TERMINAL_SESSION_EXISTS")
    );
    assert_eq!(t.status(&t.guest, &session, &request).await, "pending");
    assert!(t.registry(|r| r.rooms.is_empty()));

    // A refusal stands until the request would have expired.
    let answer = t
        .request(&t.host, Method::POST, &session, &request, "/deny")
        .await;
    assert_eq!(answer, (StatusCode::OK, json!({"denied": true})));
    let answer = t
        .request(&t.host, Method::POST, &session, &request, "/deny")
        .await;
    assert_eq!(answer, (StatusCode::OK, json!({"denied": false})));
    t.audited("join_denied", Some(&t.host), &t.guest).await;
    assert_eq!(t.status(&t.guest, &session, &request).await, "denied");
    assert_eq!(
        code(&t.ask(&t.guest, &session).await),
        (StatusCode::TOO_MANY_REQUESTS, "CLOUD_SSH_BUSY")
    );
    // Withdrawing the refused request does not clear the way.
    let answer = t
        .request(&t.guest, Method::DELETE, &session, &request, "")
        .await;
    assert_eq!(answer.0, StatusCode::OK);
    assert_eq!(code(&t.ask(&t.guest, &session).await).1, "CLOUD_SSH_BUSY");
    let answer = t.create(&session, &expires_at, &t.guest, &request).await;
    assert_eq!(code(&answer).1, "TERMINAL_JOIN_REQUEST_UNAVAILABLE");

    // An expired request is reported, then forgotten; it cannot be approved.
    let request = t.asked(&t.second, &session).await;
    let age = |by: u64| {
        t.registry(|r| {
            let request = r
                .offers
                .get_mut(&session)
                .unwrap()
                .requests
                .get_mut(&request)
                .unwrap();
            request.expires = Instant::now() - Duration::from_secs(by);
        })
    };
    age(0);
    assert_eq!(t.status(&t.second, &session, &request).await, "expired");
    let answer = t.create(&session, &expires_at, &t.second, &request).await;
    assert_eq!(code(&answer).1, "TERMINAL_JOIN_REQUEST_UNAVAILABLE");
    age(REQUEST_SECONDS + 1);
    assert_eq!(
        t.request(&t.second, Method::GET, &session, &request, "")
            .await
            .0,
        StatusCode::NOT_FOUND
    );

    // A requester who signed out cannot be let in.
    let request = t.asked(&t.second, &session).await;
    t.sql(
        "UPDATE sessions SET revoked_at='x' WHERE user_id=?",
        &t.second.user_id,
    )
    .await;
    let answer = t.create(&session, &expires_at, &t.second, &request).await;
    assert_eq!(
        code(&answer),
        (StatusCode::FORBIDDEN, "TERMINAL_OBSERVER_NOT_AUTHORIZED")
    );
    let (_, value) = t.offer(&t.host, &client, &[&session]).await;
    assert_eq!(value["requests"], json!([]));
    assert_eq!(t.ask(&t.second, &session).await.0, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn disabled_accounts_revoked_devices_and_lost_roles_end_offers_and_rooms() {
    for change in [
        "UPDATE users SET status='disabled' WHERE user_id=?",
        "UPDATE devices SET status='revoked' WHERE user_id=?",
        "UPDATE sessions SET revoked_at='x' WHERE user_id=?",
        "UPDATE vault_members SET role='viewer' WHERE user_id=?",
        "UPDATE vault_members SET state='removed' WHERE user_id=?",
    ] {
        let t = team().await;
        let (other, _) = t.offered().await;
        let (session, _, mut host, mut guest) = t.joined().await;
        t.sql(change, &t.host.user_id).await;
        closed(&mut host).await;
        assert_eq!(
            closed(&mut guest).await,
            (1000, "SESSION_ENDED".into()),
            "{change}"
        );
        let (_, value) = t.call(&t.guest, Method::GET, "terminal-offers", None).await;
        assert_eq!(value["sessions"], json!([]), "{change}");
        for id in [&session, &other] {
            assert_eq!(
                t.ask(&t.second, id).await.0,
                StatusCode::NOT_FOUND,
                "{change}"
            );
        }
    }
}

#[tokio::test]
async fn offers_and_approvals_are_bounded_and_lapse() {
    let t = team().await;
    let client = Uuid::new_v4().to_string();
    let ids: Vec<String> = (0..65).map(|_| Uuid::new_v4().to_string()).collect();
    let all: Vec<&str> = ids.iter().map(String::as_str).collect();
    let answer = t.offer(&t.host, &client, &all).await;
    assert_eq!(
        code(&answer),
        (StatusCode::UNPROCESSABLE_ENTITY, "INVALID_ENVELOPE")
    );
    assert_eq!(
        t.offer(&t.host, &client, &[all[0], all[0]]).await.0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(
        t.offer(&t.host, &client, &all[..64]).await.0,
        StatusCode::OK
    );
    // A host record of no Vault of ours is never listed.
    let mut foreign = t.session(all[0]);
    foreign["host_id"] = json!(Uuid::new_v4().to_string());
    let body = json!({"client_id": client, "sessions": [foreign]});
    assert_eq!(
        t.call(&t.host, Method::PUT, "terminal-offers", Some(body))
            .await
            .0,
        StatusCode::OK
    );
    let (_, value) = t.call(&t.guest, Method::GET, "terminal-offers", None).await;
    assert_eq!(value["sessions"], json!([]), "replaced by nothing showable");
    for _ in 0..MAX_WINDOWS_PER_USER_VAULT {
        t.offered().await;
    }
    let answer = t
        .offer(&t.host, &Uuid::new_v4().to_string(), &[all[1]])
        .await;
    assert_eq!(
        code(&answer),
        (StatusCode::CONFLICT, "TERMINAL_OFFER_LIMIT")
    );
    // An offer lapses, with its requests.
    t.registry(|r| {
        r.offers
            .values_mut()
            .for_each(|o| o.expires = Instant::now())
    });
    let (_, value) = t.call(&t.guest, Method::GET, "terminal-offers", None).await;
    assert_eq!(value["sessions"], json!([]));
    assert!(t.registry(|r| r.offers.is_empty()));

    // At most eight requests wait for one session.
    let (session, _) = t.offered().await;
    let mut more = Vec::new();
    for index in 0..9 {
        let account = t
            .world
            .account(&format!("offer-many-{index}@example.test"))
            .await;
        t.sql(
            &format!("INSERT INTO vault_members(vault_id,user_id,role,state,added_at) VALUES('{}',?,'editor','active','now')", t.vault),
            &account.user_id,
        )
        .await;
        more.push(account);
    }
    for account in &more[..8] {
        t.asked(account, &session).await;
    }
    assert_eq!(code(&t.ask(&more[8], &session).await).1, "CLOUD_SSH_BUSY");

    // At most eight guests in a room.
    t.registry(|r| r.offers.get_mut(&session).unwrap().requests.clear());
    let expires_at = after(3600);
    let request = t.asked(&more[0], &session).await;
    assert_eq!(
        t.create(&session, &expires_at, &more[0], &request).await.0,
        StatusCode::OK
    );
    for account in &more[1..8] {
        let request = t.asked(account, &session).await;
        assert_eq!(
            t.further(&session, &expires_at, account, &request).await.0,
            StatusCode::OK
        );
    }
    let request = t.asked(&more[8], &session).await;
    let answer = t.further(&session, &expires_at, &more[8], &request).await;
    assert_eq!(
        code(&answer),
        (StatusCode::CONFLICT, "TERMINAL_OBSERVER_LIMIT")
    );

    // An approval nobody used lapses and frees the place.
    let target = Target {
        user_id: more[1].user_id.clone(),
        device_id: more[1].device_id.clone(),
    };
    t.registry(|r| {
        let guest = r
            .shared
            .get_mut(&session)
            .unwrap()
            .guests
            .get_mut(&target)
            .unwrap();
        guest.idle_since = Some(Instant::now() - UNUSED_APPROVAL);
    });
    assert_eq!(
        t.further(&session, &expires_at, &more[8], &request).await.0,
        StatusCode::OK
    );
    let suffix = format!("terminal-sessions/{session}/ticket");
    assert_eq!(
        t.call(&more[1], Method::POST, &suffix, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        t.call(&more[2], Method::POST, &suffix, None).await.0,
        StatusCode::OK
    );
}

#[tokio::test]
async fn the_further_guest_route_refuses_everyone_but_the_host() {
    let t = team().await;
    let (session, expires_at, _host, mut guest) = t.joined().await;
    let request = t.asked(&t.second, &session).await;
    let suffix = format!("terminal-sessions/{session}/observers");
    let body = t.further_body(&session, &expires_at, &t.second, &request);
    for (account, status) in [
        (&t.guest, StatusCode::NOT_FOUND),
        (&t.stranger, StatusCode::NOT_FOUND),
        (&t.viewer, StatusCode::FORBIDDEN),
    ] {
        let answer = t
            .call(account, Method::POST, &suffix, Some(body.clone()))
            .await;
        assert_eq!(answer.0, status);
    }
    let wrong = format!("terminal-sessions/{}/observers", Uuid::new_v4());
    assert_eq!(
        t.call(&t.host, Method::POST, &wrong, Some(body)).await.0,
        StatusCode::NOT_FOUND
    );
    // The keybox must carry the room's expiry.
    let answer = t.further(&session, &after(7200), &t.second, &request).await;
    assert_eq!(
        code(&answer),
        (StatusCode::UNPROCESSABLE_ENTITY, "INVALID_ENVELOPE")
    );

    // Withdrawing an approval that was never used takes it away.
    assert_eq!(
        t.further(&session, &expires_at, &t.second, &request)
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        t.request(&t.second, Method::DELETE, &session, &request, "")
            .await
            .0,
        StatusCode::OK
    );
    let ticket = format!("terminal-sessions/{session}/ticket");
    assert_eq!(
        t.call(&t.second, Method::POST, &ticket, None).await.0,
        StatusCode::NOT_FOUND
    );

    // Coming back with a live approval needs no new answer.
    guest.close(None).await.unwrap();
    let request = t.asked(&t.guest, &session).await;
    assert_eq!(t.status(&t.guest, &session, &request).await, "approved");

    // A changed membership version ends the room, as ever.
    let mut again = t.observe(&t.guest, &session).await;
    t.sql(
        "UPDATE vaults SET membership_version=2 WHERE vault_id=?",
        &t.vault,
    )
    .await;
    assert_eq!(closed(&mut again).await, (1000, "SESSION_ENDED".into()));
}

#[tokio::test]
async fn a_v3_byte_limit_is_per_hour() {
    let t = team().await;
    let (session, _, mut host, mut guest) = t.joined().await;
    t.registry(|r| {
        r.rooms.get_mut(&session).unwrap().total_bytes = MAX_SESSION_TOTAL_BYTES;
        r.shared.get_mut(&session).unwrap().bytes_window_started -= BYTES_WINDOW_SECONDS;
    });
    say(&mut host, output(&t, &session, &t.guest, 1)).await;
    until(&mut guest, of_type("frame")).await;
    t.registry(|r| r.rooms.get_mut(&session).unwrap().total_bytes = MAX_SESSION_TOTAL_BYTES);
    say(&mut host, output(&t, &session, &t.guest, 2)).await;
    assert_eq!(closed(&mut host).await, (1008, "PROTOCOL_ERROR".into()));
}

#[tokio::test]
async fn a_v2_viewer_gets_no_lease_and_loses_a_running_one() {
    let t = team().await;
    let session = Uuid::new_v4().to_string();
    let expires_at = after(600);
    let body = json!({"protocol_version": 2, "session_id": session, "expires_at": expires_at,
        "observers": [
            {"user_id": t.guest.user_id, "device_id": t.guest.device_id,
             "keybox": keybox(&t, &session, &expires_at, &t.guest, 7)},
            {"user_id": t.viewer.user_id, "device_id": t.viewer.device_id,
             "keybox": keybox(&t, &session, &expires_at, &t.viewer, 7)}]});
    let (status, value) = t
        .call(&t.host, Method::POST, "terminal-sessions", Some(body))
        .await;
    assert_eq!(status, StatusCode::OK, "{value}");
    let mut host = t.open(&text(&value, "host_ticket")).await;
    let mut guest = t.observe(&t.guest, &session).await;
    let (_, answer) = t.grant(&session, &t.viewer, 1, 60).await;
    assert_eq!(code(&answer), (StatusCode::FORBIDDEN, "VAULT_READ_ONLY"));
    let (lease, (status, value)) = t.grant(&session, &t.guest, 1, 60).await;
    assert_eq!(status, StatusCode::OK, "{value}");
    assert_eq!(
        next(&mut guest).await["type"],
        "controller_lease_granted",
        "no v3 messages"
    );
    let mut keys = t.controller(&t.guest, &session).await;
    say(&mut keys, input(&t, &session, &t.guest, &lease, 1, 1)).await;
    assert_eq!(next(&mut host).await["type"], "input", "no v3 messages");
    // Restricted by an organization: the membership version does not change.
    t.sql(
        "INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) SELECT vault_id,user_id,'viewer',0 FROM vault_members WHERE user_id=?",
        &t.guest.user_id,
    )
    .await;
    assert_eq!(closed(&mut keys).await, (4003, "CONTROL_REVOKED".into()));
    assert_eq!(next(&mut host).await["type"], "controller_lease_ended");
    assert_eq!(next(&mut guest).await["type"], "controller_lease_ended");
    assert!(t.audit().await.is_empty(), "v2 stays audit silent");
}

#[tokio::test]
async fn joining_is_advertised_with_collaboration_and_closed_without_it() {
    assert!(crate::terminal_collaboration_enabled(None));
    assert!(crate::terminal_collaboration_enabled(Some("true".into())));
    assert!(!crate::terminal_collaboration_enabled(Some("false".into())));
    for on in [true, false] {
        let mut world = World::new().await;
        switch_on(&mut world, on);
        let owner = world.account("offer-caps@example.test").await;
        let vault = world.vault(&owner, &[]).await;
        let (_, info) = world
            .bearer(&owner, Method::GET, "/api/v1/instance", None)
            .await;
        let capabilities = info["capabilities"].as_array().unwrap();
        for name in ["terminal_collaboration", "terminal_join_v1"] {
            assert_eq!(capabilities.contains(&json!(name)), on, "{name}");
        }
        let path = format!("/api/v1/vaults/{vault}/terminal-offers");
        let (status, _) = world.bearer(&owner, Method::GET, &path, None).await;
        assert_eq!(
            status,
            if on {
                StatusCode::OK
            } else {
                StatusCode::SERVICE_UNAVAILABLE
            }
        );
        world.state.db.close().await;
    }
    let id = Uuid::new_v4();
    for (method, suffix) in [
        (Method::GET, "terminal-offers".to_owned()),
        (Method::PUT, "terminal-offers".to_owned()),
        (Method::POST, format!("terminal-offers/{id}/join-requests")),
        (
            Method::GET,
            format!("terminal-offers/{id}/join-requests/{id}"),
        ),
        (
            Method::DELETE,
            format!("terminal-offers/{id}/join-requests/{id}"),
        ),
        (
            Method::POST,
            format!("terminal-offers/{id}/join-requests/{id}/deny"),
        ),
        (Method::POST, format!("terminal-sessions/{id}/observers")),
        (
            Method::POST,
            format!("terminal-sessions/{id}/control-requests"),
        ),
        (
            Method::DELETE,
            format!("terminal-sessions/{id}/control-requests/{id}"),
        ),
        (
            Method::POST,
            format!("terminal-sessions/{id}/control-requests/{id}/deny"),
        ),
    ] {
        let path = format!("/api/v1/vaults/{id}/{suffix}");
        assert!(
            !crate::pg_sync_route_is_supported(&method, &path),
            "{suffix}"
        );
    }
}

#[tokio::test]
async fn a_dead_link_is_given_up_and_a_guest_who_reconnects_replaces_theirs() {
    let t = team().await;
    let beat = Duration::from_millis(200);
    t.registry(|registry| registry.heartbeat = Some(beat));
    let (session, _, mut host, mut first) = t.joined().await;

    // The device connects again while the server still holds its first socket.
    let mut second = t.observe(&t.guest, &session).await;
    until(&mut host, |f| people(f).len() == 1).await;
    until(&mut host, |f| people(f).len() == 2).await;
    until(&mut second, |f| people(f).len() == 2).await;
    assert_eq!(closed(&mut first).await, (1000, "SESSION_ENDED".to_owned()));

    // Both answer for longer than a silent socket is kept.
    let answering = tokio::time::Instant::now() + beat * 8;
    while tokio::time::Instant::now() < answering {
        for ws in [&mut host, &mut second] {
            match timeout(beat / 4, ws.next()).await {
                Err(_) | Ok(Some(Ok(WsMessage::Ping(_)))) => {}
                Ok(Some(Ok(WsMessage::Text(text)))) => assert_eq!(text.as_str(), ALIVE_FRAME),
                other => panic!("unexpected message: {other:?}"),
            }
        }
    }

    // Nothing reads the guest's socket any more, so nothing answers for it.
    until(&mut host, |f| people(f).len() == 1).await;
    // The approval still stands: the device may come back.
    let mut third = t.observe(&t.guest, &session).await;
    until(&mut third, |f| people(f).len() == 2).await;
}
