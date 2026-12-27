//! `/remote/v1/control` (protocol §6). Origin exact-or-absent, a pre-auth
//! admission permit until the first frame, a one-use ticket in the `hello`
//! frame, then the authenticated loop: Ping every 40 s, idle close at 100 s,
//! inbound rate 20/s (burst 60), a 64-message outbound queue with a 1 s send
//! deadline, and the client frames of §6.3.

use std::{net::SocketAddr, sync::Arc, time::Duration};

use axum::{
    extract::{
        ConnectInfo, State,
        ws::{CloseFrame, Message, WebSocketUpgrade},
    },
    http::{
        HeaderMap, StatusCode,
        header::{ORIGIN, USER_AGENT},
    },
    response::{IntoResponse, Response},
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use chrono::{SecondsFormat, Utc};
use futures_util::{Sink, SinkExt, Stream, StreamExt};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::Row;
use tokio::time::{Instant, MissedTickBehavior, interval_at, sleep_until, timeout};
use uuid::Uuid;

use super::{
    advert::{self, PLATFORMS, PersistOutcome, plain_text},
    limits::InboundRate,
    registry::{
        Admission, AdmitError, CloseReason, ControlTicket, DeviceInfo, Registered, RemoteHub,
        Roles, StoredAdvert,
    },
    state::{MAX_SESSIONS_PER_INSTANCE, MAX_STATE_FRAME_BYTES, SessionEntry, StateOp},
};
use crate::{
    ApiError, AppState, device_activity, network_protection,
    remote_contracts::{SessionWatch, TargetRouter},
};

pub(crate) const FIRST_FRAME_TIMEOUT: Duration = Duration::from_secs(10);
pub(crate) const FIRST_FRAME_MAX_BYTES: usize = 4096;
pub(crate) const MAX_MESSAGE_BYTES: usize = 65_536;
/// Transport ceiling; larger messages than `MAX_MESSAGE_BYTES` below this
/// get a clean `1009` close, anything above it drops the connection.
const TRANSPORT_MAX_MESSAGE_BYTES: usize = 2 * MAX_MESSAGE_BYTES;
pub(crate) const HEARTBEAT_SECONDS: u64 = 40;
pub(crate) const PING_INTERVAL: Duration = Duration::from_secs(HEARTBEAT_SECONDS);
pub(crate) const IDLE_TIMEOUT: Duration = Duration::from_secs(100);
pub(crate) const SEND_TIMEOUT: Duration = Duration::from_secs(1);
const STATE_MIN_INTERVAL_MS: u64 = 250;
const DECLINE_CODES: &[&str] = &["REMOTE_ACCESS_OFF", "DEVICE_LOCKED", "PEER_DENIED", "LIMIT"];
const MAX_CLIENT_VERSION_CHARS: usize = 64;
const MAX_DEVICE_NAME_CHARS: usize = 120;

pub(crate) fn disabled() -> ApiError {
    ApiError::new(
        StatusCode::SERVICE_UNAVAILABLE,
        "REMOTE_ACCESS_DISABLED",
        "remote access is not enabled on this server",
    )
}

pub(crate) fn busy() -> ApiError {
    ApiError::new(
        StatusCode::SERVICE_UNAVAILABLE,
        "REMOTE_BUSY",
        "remote access capacity is temporarily full",
    )
}

/// Exactly one `Origin` equal to the public origin, or none (native clients).
pub(crate) fn origin_allowed(expected: &str, headers: &HeaderMap) -> bool {
    let mut values = headers.get_all(ORIGIN).iter();
    match (values.next(), values.next()) {
        (None, _) => true,
        (Some(value), None) => value.to_str().ok() == Some(expected),
        _ => false,
    }
}

/// `iid`: 16 random bytes as canonical base64url without padding.
pub(crate) fn is_instance_id(value: &str) -> bool {
    value.len() == 22
        && URL_SAFE_NO_PAD
            .decode(value)
            .is_ok_and(|bytes| bytes.len() == 16)
}

/// Request metadata kept for the `hello` activity record of Web clients.
struct UpgradeContext {
    user_agent: Option<String>,
    client_ip: String,
}

pub(crate) async fn connect(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Result<Response, ApiError> {
    let hub = state.remote_access.clone();
    if !hub.enabled() {
        return Err(disabled());
    }
    let Some(expected_origin) = hub.public_origin() else {
        return Err(disabled());
    };
    if !origin_allowed(&expected_origin, &headers) {
        return Err(ApiError::forbidden(
            "ORIGIN_DENIED",
            "websocket origin is not allowed",
        ));
    }
    let ip = device_activity::client_ip(peer.ip(), &headers, &state.device_trusted_proxies);
    let Some(permit) = hub
        .inner
        .preauth
        .try_acquire(network_protection::client_network(ip))
    else {
        return Err(busy());
    };
    let context = UpgradeContext {
        user_agent: headers
            .get(USER_AGENT)
            .and_then(|value| value.to_str().ok())
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(|value| value.chars().take(1024).collect()),
        client_ip: ip.to_string(),
    };
    Ok(ws
        .max_message_size(TRANSPORT_MAX_MESSAGE_BYTES)
        .max_frame_size(TRANSPORT_MAX_MESSAGE_BYTES)
        .on_upgrade(move |socket| async move {
            let hello = first_frame(socket).await;
            let Some((mut socket, hello)) = hello else {
                drop(permit);
                return;
            };
            let admitted = admit(&state, &hub, &hello, &context).await;
            // The pre-auth permit ends with the first frame, whatever its result.
            drop(permit);
            let admission = match admitted {
                Ok(admission) => admission,
                Err(reason) => {
                    send_close(&mut socket, reason).await;
                    return;
                }
            };
            let principal = admission.principal.clone();
            // Watch the login session before the socket becomes visible, so a
            // revocation from here on is seen by the next sweep.
            let session = hub.watch_session(&principal.session_id);
            let registered = match hub.register(admission) {
                Ok(registered) => registered,
                Err(AdmitError::Disabled) => {
                    send_close(&mut socket, CloseReason::FORBIDDEN).await;
                    return;
                }
                Err(_) => {
                    send_close(&mut socket, CloseReason::LIMIT).await;
                    return;
                }
            };
            tracing::info!(
                connection_id = %registered.connection_id,
                device_id = %principal.device_id,
                primary = hello.primary,
                "remote access control socket connected"
            );
            let welcome = json!({
                "type": "welcome",
                "v": 1,
                "connection_id": registered.connection_id,
                "account_id": principal.user_id,
                "device_id": principal.device_id,
                "heartbeat_seconds": HEARTBEAT_SECONDS,
                "server_time": Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true),
                "limits": {
                    "max_message_bytes": MAX_MESSAGE_BYTES,
                    "max_sessions_per_instance": MAX_SESSIONS_PER_INSTANCE,
                    "state_min_interval_ms": STATE_MIN_INTERVAL_MS,
                },
            });
            if !send(&mut socket, Message::Text(welcome.to_string().into())).await {
                return;
            }
            let connection_id = registered.connection_id;
            let close = run(
                socket,
                LoopContext {
                    state: Some(state.clone()),
                    hub: hub.clone(),
                    principal: principal.clone(),
                    connection_id,
                },
                registered,
                session,
            )
            .await;
            tracing::info!(
                connection_id = %connection_id,
                device_id = %principal.device_id,
                close_code = close.map(|reason| reason.code),
                "remote access control socket closed"
            );
        })
        .into_response())
}

// No `Debug`: the hello carries the raw ticket and must never be logged.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ClientInfo {
    platform: String,
    version: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Hello {
    #[serde(rename = "type")]
    kind: String,
    v: u32,
    ticket: String,
    instance_id: String,
    primary: bool,
    roles: Vec<String>,
    client: ClientInfo,
    #[serde(default)]
    device_name: Option<String>,
}

impl Hello {
    fn roles(&self) -> Option<Roles> {
        if self.roles.is_empty() || self.roles.len() > 2 {
            return None;
        }
        let mut roles = Roles::default();
        for role in &self.roles {
            let slot = match role.as_str() {
                "target" => &mut roles.target,
                "requester" => &mut roles.requester,
                _ => return None,
            };
            if std::mem::replace(slot, true) {
                return None;
            }
        }
        Some(roles)
    }

    fn device_name(&self) -> Option<&str> {
        self.device_name
            .as_deref()
            .map(str::trim)
            .filter(|name| !name.is_empty())
    }

    fn valid(&self) -> bool {
        self.kind == "hello"
            && self.v == 1
            && super::tickets::is_ticket(&self.ticket)
            && is_instance_id(&self.instance_id)
            && self.roles().is_some()
            && PLATFORMS.contains(&self.client.platform.as_str())
            && plain_text(&self.client.version, MAX_CLIENT_VERSION_CHARS)
            && self
                .device_name()
                .is_none_or(|name| plain_text(name, MAX_DEVICE_NAME_CHARS))
    }
}

/// Waits for the `hello` frame. Control frames before it are tolerated;
/// anything else closes the socket with the matching code.
async fn first_frame<S>(mut socket: S) -> Option<(S, Hello)>
where
    S: Stream<Item = Result<Message, axum::Error>> + Sink<Message, Error = axum::Error> + Unpin,
{
    let deadline = Instant::now() + FIRST_FRAME_TIMEOUT;
    loop {
        let message = match tokio::time::timeout_at(deadline, socket.next()).await {
            Err(_) => {
                send_close(&mut socket, CloseReason::TIMEOUT).await;
                return None;
            }
            Ok(None | Some(Err(_)) | Some(Ok(Message::Close(_)))) => return None,
            Ok(Some(Ok(message))) => message,
        };
        match message {
            Message::Ping(_) | Message::Pong(_) => continue,
            Message::Text(text) if text.len() > FIRST_FRAME_MAX_BYTES => {
                send_close(&mut socket, CloseReason::TOO_LARGE).await;
                return None;
            }
            Message::Text(text) => match serde_json::from_str::<Hello>(&text) {
                Ok(hello) if hello.valid() => return Some((socket, hello)),
                _ => {
                    send_close(&mut socket, CloseReason::PROTOCOL).await;
                    return None;
                }
            },
            _ => {
                send_close(&mut socket, CloseReason::PROTOCOL).await;
                return None;
            }
        }
    }
}

/// Consumes the ticket, rechecks the login session, user and device, and
/// records the device activity of this `hello` (design I25).
async fn admit(
    state: &AppState,
    hub: &RemoteHub,
    hello: &Hello,
    context: &UpgradeContext,
) -> Result<Admission, CloseReason> {
    let now = Utc::now();
    let Some(ControlTicket {
        principal,
        instance_id,
    }) = hub.inner.tickets.consume(&hello.ticket, now.timestamp())
    else {
        return Err(CloseReason::AUTH);
    };
    if instance_id != hello.instance_id {
        return Err(CloseReason::AUTH);
    }
    let internal = |_| CloseReason {
        code: 4500,
        reason: "INTERNAL",
    };
    let mut tx = state.db.begin().await.map_err(internal)?;
    let session = sqlx::query_as::<_, (Option<String>, String)>(
        "UPDATE sessions SET revoked_at=revoked_at WHERE session_id=? AND user_id=? AND device_id=? RETURNING revoked_at,refresh_expires_at",
    )
    .bind(&principal.session_id)
    .bind(&principal.user_id)
    .bind(&principal.device_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(internal)?;
    let Some((revoked_at, refresh_expires_at)) = session else {
        return Err(CloseReason::AUTH);
    };
    let refresh_live = chrono::DateTime::parse_from_rfc3339(&refresh_expires_at)
        .is_ok_and(|expires| expires > now);
    if revoked_at.is_some() || !refresh_live {
        return Err(CloseReason::AUTH);
    }
    let row = sqlx::query(
        "SELECT u.status AS user_status,d.status AS device_status,d.name,a.device_name,a.platform,\
                r.advert_json,r.advert_signature,r.last_online_at \
         FROM devices d JOIN users u ON u.user_id=d.user_id \
         LEFT JOIN device_activity a ON a.device_id=d.device_id \
         LEFT JOIN remote_access_devices r ON r.device_id=d.device_id AND r.user_id=d.user_id \
         WHERE d.device_id=? AND d.user_id=?",
    )
    .bind(&principal.device_id)
    .bind(&principal.user_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(internal)?
    .ok_or(CloseReason::AUTH)?;
    let user_status: String = row.try_get("user_status").map_err(internal)?;
    let device_status: String = row.try_get("device_status").map_err(internal)?;
    if user_status != "active" || device_status != "active" {
        return Err(CloseReason::FORBIDDEN);
    }
    if crate::business::access::enabled(state) {
        let rights=crate::business::access::get(&mut tx,&principal.user_id).await.map_err(|_|CloseReason::FORBIDDEN)?;
        rights.require(crate::business::access::BASIC).map_err(|_|CloseReason::FORBIDDEN)?;
    }
    let stored_name: Option<String> = row.try_get("device_name").map_err(internal)?;
    let stored_platform: Option<String> = row.try_get("platform").map_err(internal)?;
    let advert_json: Option<String> = row.try_get("advert_json").map_err(internal)?;
    let advert_signature: Option<String> = row.try_get("advert_signature").map_err(internal)?;
    let platform = hello.client.platform.as_str();
    let web = platform == "web";
    let reported_name = if web { None } else { hello.device_name() };
    if platform != "unknown" {
        sqlx::query(device_activity::SQLITE_ACTIVITY_UPSERT)
            .bind(&principal.device_id)
            .bind(platform)
            .bind(reported_name)
            .bind(if web {
                context.user_agent.as_deref()
            } else {
                None
            })
            .bind(web.then_some(context.client_ip.as_str()))
            .bind(device_activity::PREVIOUS_IP_LIMIT + 1)
            .execute(&mut *tx)
            .await
            .map_err(internal)?;
    }
    let now_text = now.to_rfc3339_opts(SecondsFormat::Secs, true);
    sqlx::query(
        "UPDATE remote_access_devices SET last_online_at=? WHERE device_id=? AND user_id=?",
    )
    .bind(&now_text)
    .bind(&principal.device_id)
    .bind(&principal.user_id)
    .execute(&mut *tx)
    .await
    .map_err(internal)?;
    tx.commit().await.map_err(internal)?;
    let roles = hello.roles().unwrap_or_default();
    Ok(Admission {
        principal,
        instance_id,
        primary: hello.primary,
        roles,
        info: DeviceInfo {
            enrollment_name: row.try_get("name").map_err(internal)?,
            activity_name: if platform == "unknown" {
                stored_name
            } else {
                reported_name.map(str::to_owned)
            },
            activity_platform: if platform == "unknown" {
                stored_platform
            } else {
                Some(platform.to_owned())
            },
            advert: advert_json
                .zip(advert_signature)
                .and_then(|(json, signature)| StoredAdvert::from_row(json, signature)),
            last_online_at: Some(now_text),
        },
    })
}

pub(crate) struct LoopContext {
    /// `None` only in unit tests of the in-memory loop, where adverts are not
    /// persisted.
    pub state: Option<AppState>,
    pub hub: Arc<RemoteHub>,
    pub principal: crate::remote_contracts::Principal,
    pub connection_id: Uuid,
}

async fn send<S>(socket: &mut S, message: Message) -> bool
where
    S: Sink<Message, Error = axum::Error> + Unpin,
{
    matches!(
        timeout(SEND_TIMEOUT, socket.send(message)).await,
        Ok(Ok(()))
    )
}

async fn send_close<S>(socket: &mut S, reason: CloseReason) -> bool
where
    S: Sink<Message, Error = axum::Error> + Unpin,
{
    send(
        socket,
        Message::Close(Some(CloseFrame {
            code: reason.code,
            reason: reason.reason.into(),
        })),
    )
    .await
}

/// The authenticated loop. Returns the close it sent, if any.
pub(crate) async fn run<S>(
    mut socket: S,
    context: LoopContext,
    mut registered: Registered,
    mut session: SessionWatch,
) -> Option<CloseReason>
where
    S: Stream<Item = Result<Message, axum::Error>>
        + Sink<Message, Error = axum::Error>
        + Unpin
        + Send,
{
    let mut rate = InboundRate::control();
    let mut last_inbound = Instant::now();
    let mut ping = interval_at(Instant::now() + PING_INTERVAL, PING_INTERVAL);
    ping.set_missed_tick_behavior(MissedTickBehavior::Delay);
    let mut session_open = true;
    let close = loop {
        let idle_deadline = last_inbound + IDLE_TIMEOUT;
        tokio::select! {
            biased;
            changed = registered.close.changed() => {
                let reason = *registered.close.borrow_and_update();
                break match (changed, reason) {
                    (_, Some(reason)) => Some(reason),
                    _ => Some(CloseReason { code: 4500, reason: "INTERNAL" }),
                };
            }
            changed = session.revoked.changed(), if session_open => {
                if changed.is_err() {
                    session_open = false;
                } else if *session.revoked.borrow_and_update() {
                    break Some(CloseReason::AUTH);
                }
            }
            frame = registered.outbound.recv() => {
                let Some(frame) = frame else {
                    break Some(CloseReason { code: 4500, reason: "INTERNAL" });
                };
                if !send(&mut socket, Message::Text(frame.into())).await {
                    break Some(CloseReason::TIMEOUT);
                }
            }
            message = socket.next() => {
                let message = match message {
                    None | Some(Err(_)) => break None,
                    Some(Ok(message)) => message,
                };
                match message {
                    Message::Close(_) => {
                        // Flush the echo that the transport queued.
                        let _ = timeout(SEND_TIMEOUT, socket.flush()).await;
                        break None;
                    }
                    Message::Pong(_) => last_inbound = Instant::now(),
                    Message::Ping(payload) => {
                        last_inbound = Instant::now();
                        if !rate.admit() {
                            break Some(CloseReason::RATE_LIMITED);
                        }
                        if !send(&mut socket, Message::Pong(payload)).await {
                            break Some(CloseReason::TIMEOUT);
                        }
                    }
                    Message::Binary(_) => break Some(CloseReason::PROTOCOL),
                    Message::Text(text) => {
                        last_inbound = Instant::now();
                        if !rate.admit() {
                            break Some(CloseReason::RATE_LIMITED);
                        }
                        if text.len() > MAX_MESSAGE_BYTES {
                            break Some(CloseReason::TOO_LARGE);
                        }
                        match handle_text(&context, &text).await {
                            Reply::Frame(frame) => {
                                if !send(&mut socket, Message::Text(frame.to_string().into())).await {
                                    break Some(CloseReason::TIMEOUT);
                                }
                            }
                            Reply::Close(reason) => break Some(reason),
                        }
                    }
                }
            }
            _ = ping.tick() => {
                if !send(&mut socket, Message::Ping(Vec::new().into())).await {
                    break Some(CloseReason::TIMEOUT);
                }
            }
            _ = sleep_until(idle_deadline) => break Some(CloseReason::TIMEOUT),
        }
    };
    if let Some(reason) = close {
        if reason == CloseReason::SHUTDOWN {
            // `bye` and anything queued before it go out ahead of the close.
            while let Ok(frame) = registered.outbound.try_recv() {
                if !send(&mut socket, Message::Text(frame.into())).await {
                    break;
                }
            }
        }
        send_close(&mut socket, reason).await;
    }
    drop(registered);
    close
}

enum Reply {
    Frame(Value),
    Close(CloseReason),
}

fn ack(id: &str) -> Reply {
    Reply::Frame(json!({"type": "ack", "id": id}))
}

fn error(id: &str, code: &str) -> Reply {
    Reply::Frame(json!({"type": "error", "id": id, "code": code}))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AdvertiseFrame {
    #[serde(rename = "type")]
    _kind: String,
    #[serde(rename = "id")]
    _id: String,
    advert: Value,
    signature: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SnapshotFrame {
    #[serde(rename = "type")]
    _kind: String,
    #[serde(rename = "id")]
    _id: String,
    sessions: Vec<Value>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct UpdateFrame {
    #[serde(rename = "type")]
    _kind: String,
    #[serde(rename = "id")]
    _id: String,
    #[serde(default)]
    upsert: Vec<Value>,
    #[serde(default)]
    remove: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct BareFrame {
    #[serde(rename = "type")]
    _kind: String,
    #[serde(rename = "id")]
    _id: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TopicsFrame {
    #[serde(rename = "type")]
    _kind: String,
    #[serde(rename = "id")]
    _id: String,
    topics: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct DeclineFrame {
    #[serde(rename = "type")]
    _kind: String,
    #[serde(rename = "id")]
    _id: String,
    link_id: String,
    code: String,
}

fn entries(values: Vec<Value>) -> Option<Vec<SessionEntry>> {
    values
        .into_iter()
        .map(|value| serde_json::from_value::<SessionEntry>(value).ok())
        .collect()
}

async fn handle_text(context: &LoopContext, text: &str) -> Reply {
    let Ok(value) = serde_json::from_str::<Value>(text) else {
        return Reply::Close(CloseReason::PROTOCOL);
    };
    let (Some(kind), Some(id)) = (
        value.get("type").and_then(Value::as_str).map(str::to_owned),
        value.get("id").and_then(Value::as_str).map(str::to_owned),
    ) else {
        return Reply::Close(CloseReason::PROTOCOL);
    };
    if !crate::is_canonical_uuid(&id) {
        return Reply::Close(CloseReason::PROTOCOL);
    }
    let hub = &context.hub;
    match kind.as_str() {
        "advertise" => {
            let Ok(frame) = serde_json::from_value::<AdvertiseFrame>(value) else {
                return Reply::Close(CloseReason::PROTOCOL);
            };
            advertise(context, &id, frame).await
        }
        "state.snapshot" | "state.update" | "state.clear" => {
            if text.len() > MAX_STATE_FRAME_BYTES {
                return error(&id, "STATE_TOO_LARGE");
            }
            let op = match kind.as_str() {
                "state.snapshot" => match serde_json::from_value::<SnapshotFrame>(value) {
                    Ok(frame) => entries(frame.sessions).map(StateOp::Snapshot),
                    Err(_) => return Reply::Close(CloseReason::PROTOCOL),
                },
                "state.update" => match serde_json::from_value::<UpdateFrame>(value) {
                    Ok(frame) => entries(frame.upsert).map(|upsert| StateOp::Update {
                        upsert,
                        remove: frame.remove,
                    }),
                    Err(_) => return Reply::Close(CloseReason::PROTOCOL),
                },
                _ => match serde_json::from_value::<BareFrame>(value) {
                    Ok(_) => Some(StateOp::Clear),
                    Err(_) => return Reply::Close(CloseReason::PROTOCOL),
                },
            };
            let Some(op) = op else {
                return error(&id, "PROTOCOL_ERROR");
            };
            if let Err(state_error) = op.validate() {
                return error(&id, state_error.code());
            }
            match hub.apply_state(context.connection_id, op) {
                Ok(()) => ack(&id),
                Err(code) => error(&id, code),
            }
        }
        "subscribe" | "unsubscribe" => {
            let Ok(frame) = serde_json::from_value::<TopicsFrame>(value) else {
                return Reply::Close(CloseReason::PROTOCOL);
            };
            if frame.topics.is_empty() || frame.topics.iter().any(|topic| topic != "devices") {
                return error(&id, "PROTOCOL_ERROR");
            }
            match hub.subscribe(context.connection_id, kind == "subscribe") {
                Ok(()) => ack(&id),
                Err(code) => error(&id, code),
            }
        }
        "link.decline" => {
            let Ok(frame) = serde_json::from_value::<DeclineFrame>(value) else {
                return Reply::Close(CloseReason::PROTOCOL);
            };
            let Some(code) = DECLINE_CODES
                .iter()
                .copied()
                .find(|code| *code == frame.code)
            else {
                return error(&id, "PROTOCOL_ERROR");
            };
            let Ok(link_id) = Uuid::parse_str(&frame.link_id) else {
                return error(&id, "PROTOCOL_ERROR");
            };
            if !hub
                .connection_flags(context.connection_id)
                .is_some_and(|(roles, _)| roles.target)
            {
                return error(&id, "NOT_TARGET");
            }
            hub.decline(context.connection_id, link_id, code);
            ack(&id)
        }
        _ => error(&id, "PROTOCOL_ERROR"),
    }
}

async fn advertise(context: &LoopContext, id: &str, frame: AdvertiseFrame) -> Reply {
    let hub = &context.hub;
    let Some((roles, primary)) = hub.connection_flags(context.connection_id) else {
        return error(id, "INTERNAL");
    };
    if !roles.target {
        return error(id, "NOT_TARGET");
    }
    if !primary {
        return error(id, "NOT_PRIMARY");
    }
    let Some(state) = context.state.as_ref() else {
        return error(id, "INTERNAL");
    };
    let principal = &context.principal;
    let public_key =
        match advert::device_signing_key(state, &principal.user_id, &principal.device_id).await {
            Ok(Some(key)) => key,
            Ok(None) => return Reply::Close(CloseReason::FORBIDDEN),
            Err(_) => return error(id, "INTERNAL"),
        };
    let now = Utc::now();
    let verified = match advert::verify(
        &frame.advert,
        &frame.signature,
        &principal.user_id,
        &principal.device_id,
        &public_key,
        now,
    ) {
        Ok(verified) => verified,
        Err(advert_error) => return error(id, advert_error.code()),
    };
    match advert::persist(
        state,
        &principal.user_id,
        &principal.device_id,
        &verified,
        now,
    )
    .await
    {
        Ok(PersistOutcome::Stored) => {
            tracing::info!(
                connection_id = %context.connection_id,
                device_id = %principal.device_id,
                seq = verified.advert.seq,
                remote_access = verified.advert.remote_access,
                locked = verified.advert.locked,
                "remote access advert accepted"
            );
            hub.accept_advert(context.connection_id, StoredAdvert::from(verified));
            ack(id)
        }
        Ok(PersistOutcome::Stale { current_seq }) => Reply::Frame(
            json!({"type": "error", "id": id, "code": "STALE_ADVERT", "current_seq": current_seq}),
        ),
        Ok(PersistOutcome::DeviceInactive) => Reply::Close(CloseReason::FORBIDDEN),
        Err(e) if e.body.code=="HEADLESS_NODE_LIMIT"=>error(id,"HEADLESS_NODE_LIMIT"),
        Err(e) if e.body.code=="BASIC_REQUIRED"=>Reply::Close(CloseReason::FORBIDDEN),
        Err(_) => error(id, "INTERNAL"),
    }
}
