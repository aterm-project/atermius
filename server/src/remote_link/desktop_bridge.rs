//! The Web-only server desktop bridge `/remote/v1/desktop` (design §7.9b,
//! protocol §15).
//!
//! The browser speaks the `/desktop/v1/connect` protocol. The server is the
//! requester endpoint of a server-terminated link to the target device: it
//! presents the browser's server grant in `server_open`, opens exactly one
//! plaintext `egress.tcp` channel, and only after the target's ACCEPT binds a
//! one-shot listener on the bridge address for guacd to dial. guacd's RDP or
//! VNC connection is then pumped through channel 1 with DATA and WINDOW
//! credits.

use std::{
    future::Future,
    net::{IpAddr, SocketAddr},
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};

use axum::{
    body::Bytes,
    extract::{
        ConnectInfo, State,
        ws::{Message, WebSocket, WebSocketUpgrade},
    },
    http::HeaderMap,
    response::{IntoResponse, Response},
};
use chrono::Utc;
use futures_util::{Sink, SinkExt, StreamExt};
use serde::Deserialize;
use tokio::{
    io::{AsyncReadExt, AsyncWrite, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::{Notify, watch},
    time::{Instant, MissedTickBehavior, interval_at, sleep_until, timeout},
};
use zeroize::{Zeroize, Zeroizing};

use super::{
    AUDIT_LINK_OPENED, AUDIT_SERVER_DESKTOP_OPENED, Arrival, DesktopArrival, Inner, LinkInfo,
    TicketRole, audit,
    frame::{self, FrameType, Header, LinkFrames, MAX_MESSAGE, MAX_PAYLOAD, Side},
    limits::{
        ACCEPT_TIMEOUT, BRIDGE_ACCEPT_TIMEOUT, BRIDGE_WINDOW, DESKTOP_HELLO_TIMEOUT,
        DESKTOP_MAX_MESSAGE_BYTES, FIRST_FRAME_TIMEOUT, GUACD_TIMEOUT, MAX_LINK_BYTES,
        SERVER_OK_TIMEOUT,
    },
    pump::{self, CloseCmd, CloseSpec, closed, decide},
    socket::{self, AUTH, INTERNAL, close_socket, session_active},
};
use crate::{
    ApiError, AppState, device_activity, network_protection,
    remote_access::{
        control::{busy, disabled, origin_allowed},
        tickets::is_ticket,
    },
    remote_contracts::{
        LinkOffer, OfferRequester, RequesterKind, RouteError, SessionWatch, Terminator,
    },
};

const BROWSER_PROTOCOL: CloseSpec = CloseSpec::new(4400, "PROTOCOL_ERROR");
const UPSTREAM: CloseSpec = CloseSpec::new(4502, "UPSTREAM");
const NORMAL: CloseSpec = CloseSpec::new(1000, "LINK_CLOSED");
/// Browser input held while the bridge is being set up.
const MAX_PENDING_INPUT: usize = 256 * 1024;
const TCP_READ_BUFFER: usize = 32 * 1024;
/// Largest credit total the target may grant on channel 1 (protocol §17).
const MAX_SEND_CREDIT: i64 = 16 * 1024 * 1024;

fn cmd(browser: Option<CloseSpec>, target: Option<CloseSpec>, reason: &'static str) -> CloseCmd {
    CloseCmd {
        requester: browser,
        target,
        reason,
    }
}

/// The target broke the server-terminated link's rules.
fn target_violation() -> CloseCmd {
    cmd(
        Some(UPSTREAM),
        Some(CloseSpec::new(4400, "PROTOCOL_ERROR")),
        "PROTOCOL_ERROR",
    )
}

/// guacd or the bridge connection failed: the target link ends normally.
fn upstream_failed(reason: &'static str) -> CloseCmd {
    cmd(Some(UPSTREAM), Some(NORMAL), reason)
}

pub(crate) async fn connect_desktop(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Result<Response, ApiError> {
    let registry = state.remote_links.inner().clone();
    if !registry.enabled() || !registry.server_desktop_available() {
        return Err(disabled());
    }
    let Some(expected_origin) = state.remote_access.public_origin() else {
        return Err(disabled());
    };
    if !origin_allowed(&expected_origin, &headers) {
        return Err(ApiError::forbidden(
            "ORIGIN_DENIED",
            "websocket origin is not allowed",
        ));
    }
    let ip = device_activity::client_ip(peer.ip(), &headers, &state.device_trusted_proxies);
    let Some(permit) = registry
        .preauth()
        .try_acquire(network_protection::client_network(ip))
    else {
        return Err(busy());
    };
    Ok(ws
        .max_message_size(DESKTOP_MAX_MESSAGE_BYTES)
        .max_frame_size(DESKTOP_MAX_MESSAGE_BYTES)
        .on_upgrade(move |mut browser| async move {
            let close_timeout = registry.timings().close_timeout;
            let raw = read_text(&mut browser, FIRST_FRAME_TIMEOUT).await;
            let consumed = match &raw {
                Ok(raw) if is_ticket(raw) => registry.consume_ticket(raw, Utc::now().timestamp()),
                _ => None,
            };
            // The pre-auth permit covers the socket only until its ticket.
            drop(permit);
            if let Err(spec) = raw {
                if let Some(spec) = spec {
                    close_socket(&mut browser, spec, close_timeout).await;
                }
                return;
            }
            let Some(ticket) = consumed.filter(|ticket| ticket.role == TicketRole::Desktop) else {
                close_socket(&mut browser, AUTH, close_timeout).await;
                return;
            };
            match session_active(&state, &ticket.principal).await {
                Ok(true) => {}
                Ok(false) => return close_socket(&mut browser, AUTH, close_timeout).await,
                Err(()) => return close_socket(&mut browser, INTERNAL, close_timeout).await,
            }
            let hello = match read_text(&mut browser, DESKTOP_HELLO_TIMEOUT).await {
                Ok(hello) => hello,
                Err(spec) => {
                    if let Some(spec) = spec {
                        close_socket(&mut browser, spec, close_timeout).await;
                    }
                    return;
                }
            };
            let parsed = HelloCheck::parse(&hello);
            let hello = Zeroizing::new(hello);
            let Some(protocol) = parsed else {
                return close_socket(&mut browser, BROWSER_PROTOCOL, close_timeout).await;
            };
            let Ok(desktop_hello) =
                serde_json::from_str::<crate::desktop::DesktopHello>(hello.as_str())
            else {
                return close_socket(&mut browser, BROWSER_PROTOCOL, close_timeout).await;
            };
            drop(hello);
            let session = registry
                .router()
                .watch_session(&ticket.principal.session_id);
            let now = Utc::now().timestamp();
            let target_expires_at = match registry.link_target(ticket.link_id) {
                Some(target) => socket::refresh_expiry(&state, &super::target_principal(&target))
                    .await
                    .ok()
                    .flatten()
                    .map(|refresh| (now + 30).min(refresh))
                    .filter(|expires| *expires > now),
                None => None,
            };
            let arrival =
                match registry.desktop_arrived(&ticket, now, target_expires_at.unwrap_or(now)) {
                    Ok(arrival) => arrival,
                    Err(spec) => return close_socket(&mut browser, spec, close_timeout).await,
                };
            if arrival.protocol != protocol {
                decide(&arrival.info.close_tx, cmd(None, None, "PROTOCOL_MISMATCH"));
                return close_socket(&mut browser, BROWSER_PROTOCOL, close_timeout).await;
            }
            if target_expires_at.is_none() {
                decide(
                    &arrival.info.close_tx,
                    cmd(None, None, "REMOTE_TARGET_OFFLINE"),
                );
                return close_socket(
                    &mut browser,
                    CloseSpec::new(4404, "REMOTE_TARGET_OFFLINE"),
                    close_timeout,
                )
                .await;
            }
            serve(
                state,
                registry,
                browser,
                session,
                arrival,
                desktop_hello,
                target_expires_at.unwrap_or(now),
            )
            .await;
        })
        .into_response())
}

/// The `protocol` of a `DesktopHello` and the field limits that
/// `desktop::handshake` applies, checked before any link is set up.
#[derive(Deserialize)]
struct HelloCheck {
    protocol: String,
    #[serde(default)]
    certificate_sha256: Option<String>,
    #[serde(default)]
    username: String,
    #[serde(default)]
    password: String,
    #[serde(default = "default_width")]
    width: u16,
    #[serde(default = "default_height")]
    height: u16,
}

fn default_width() -> u16 {
    1280
}

fn default_height() -> u16 {
    800
}

impl Drop for HelloCheck {
    fn drop(&mut self) {
        self.username.zeroize();
        self.password.zeroize();
    }
}

impl HelloCheck {
    fn parse(text: &str) -> Option<String> {
        let check = serde_json::from_str::<HelloCheck>(text).ok()?;
        let valid = matches!(check.protocol.as_str(), "rdp" | "vnc")
            && check.certificate_sha256.as_ref().is_none_or(|pin| {
                check.protocol == "rdp"
                    && pin.len() == 64
                    && pin.bytes().all(|b| b.is_ascii_hexdigit())
            })
            && check.username.len() <= 256
            && check.password.len() <= 65536
            && !check.username.contains('\0')
            && !check.password.contains('\0')
            && (320..=4096).contains(&check.width)
            && (200..=4096).contains(&check.height);
        valid.then(|| check.protocol.clone())
    }
}

/// One text frame within `within`. `Err(None)`: the browser already left.
async fn read_text(socket: &mut WebSocket, within: Duration) -> Result<String, Option<CloseSpec>> {
    let deadline = Instant::now() + within;
    loop {
        let message = match tokio::time::timeout_at(deadline, socket.next()).await {
            Err(_) => return Err(Some(CloseSpec::new(4408, "TIMEOUT"))),
            Ok(None | Some(Err(_)) | Some(Ok(Message::Close(_)))) => return Err(None),
            Ok(Some(Ok(message))) => message,
        };
        match message {
            Message::Ping(_) | Message::Pong(_) => continue,
            Message::Text(text) => return Ok(text.to_string()),
            _ => return Err(Some(BROWSER_PROTOCOL)),
        }
    }
}

/// Counts a bound bridge listener for `LinkStats::bridge_listeners`.
struct ListenerCount(Arc<AtomicUsize>);

impl ListenerCount {
    fn new(count: Arc<AtomicUsize>) -> Self {
        count.fetch_add(1, Ordering::SeqCst);
        Self(count)
    }
}

impl Drop for ListenerCount {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

/// Browser input received before the bridge is up. Validated like any
/// input and replayed to guacd once it is connected.
#[derive(Default)]
struct PendingInput {
    messages: Vec<Bytes>,
    bytes: usize,
}

/// The target's link socket during setup, with this side's `seq`.
struct TargetLink {
    socket: WebSocket,
    frames: LinkFrames,
    /// The target's initial credit for channel 1, from its ACCEPT.
    send_window: i64,
}

enum Received {
    Frame(Header, Vec<u8>),
    /// The target closed its socket; `after_link_close` when it sent
    /// LINK_CLOSE first.
    Closed(Option<u16>, bool),
    Violation,
}

impl TargetLink {
    async fn send(&mut self, frame_type: FrameType, channel_id: u32, body: &[u8]) -> bool {
        let header = Header {
            frame_type,
            channel_id,
            seq: self.frames.next_seq(Side::Requester),
        };
        if self.frames.accept(Side::Requester, &header).is_err() {
            return false;
        }
        let message = Message::Binary(Bytes::from(frame::encode(header, body)));
        matches!(
            timeout(Duration::from_secs(30), self.socket.send(message)).await,
            Ok(Ok(()))
        )
    }

    /// The next link frame from the target, answering its PINGs.
    async fn receive(&mut self) -> Received {
        let mut link_closed = false;
        loop {
            let message = match self.socket.next().await {
                None | Some(Err(_)) => return Received::Closed(None, link_closed),
                Some(Ok(message)) => message,
            };
            let bytes = match message {
                Message::Close(frame) => {
                    return Received::Closed(frame.map(|frame| frame.code), link_closed);
                }
                Message::Ping(_) | Message::Pong(_) => continue,
                Message::Text(_) => return Received::Violation,
                Message::Binary(bytes) => bytes,
            };
            if bytes.len() > MAX_MESSAGE {
                return Received::Violation;
            }
            let Ok((header, body)) = frame::parse(&bytes) else {
                return Received::Violation;
            };
            if self.frames.accept(Side::Target, &header).is_err() {
                return Received::Violation;
            }
            match header.frame_type {
                FrameType::Ping => {
                    let body = body.to_vec();
                    if !self.send(FrameType::Pong, 0, &body).await {
                        return Received::Closed(None, link_closed);
                    }
                }
                FrameType::Pong => {}
                FrameType::LinkClose => link_closed = true,
                _ if link_closed => return Received::Violation,
                _ => return Received::Frame(header, body.to_vec()),
            }
        }
    }
}

/// How a target that closed its socket ends the bridge for the browser.
fn target_closed(code: Option<u16>, after_link_close: bool) -> CloseCmd {
    let browser = match code {
        Some(1000) if after_link_close => NORMAL,
        Some(4403) if after_link_close => CloseSpec::new(4403, "REVOKED"),
        Some(4408) if after_link_close => CloseSpec::new(4408, "TIMEOUT"),
        _ => UPSTREAM,
    };
    cmd(Some(browser), None, "TARGET_CLOSED")
}

/// Runs `step` while watching the link's close channel and the browser.
/// `None`: the bridge is closing (the decision is in the close channel).
async fn guarded<T>(
    step: impl Future<Output = T>,
    browser: &mut WebSocket,
    pending: &mut PendingInput,
    close_rx: &mut watch::Receiver<Option<CloseCmd>>,
    close_tx: &watch::Sender<Option<CloseCmd>>,
) -> Option<T> {
    tokio::pin!(step);
    loop {
        tokio::select! {
            biased;
            _ = closed(close_rx) => return None,
            output = &mut step => return Some(output),
            message = browser.next() => match message {
                Some(Ok(Message::Binary(bytes))) => {
                    if !crate::desktop::valid_input(&bytes) {
                        decide(close_tx, cmd(Some(BROWSER_PROTOCOL), Some(NORMAL), "BROWSER_PROTOCOL"));
                        return None;
                    }
                    pending.bytes += bytes.len();
                    if pending.bytes > MAX_PENDING_INPUT {
                        decide(close_tx, cmd(Some(CloseSpec::new(4429, "LIMIT")), Some(NORMAL), "LIMIT"));
                        return None;
                    }
                    pending.messages.push(bytes);
                }
                Some(Ok(Message::Ping(_) | Message::Pong(_))) => {}
                Some(Ok(Message::Close(_))) | None | Some(Err(_)) => {
                    decide(close_tx, cmd(None, Some(NORMAL), "LINK_CLOSED"));
                    return None;
                }
                Some(Ok(_)) => {
                    decide(close_tx, cmd(Some(BROWSER_PROTOCOL), Some(NORMAL), "BROWSER_PROTOCOL"));
                    return None;
                }
            },
        }
    }
}

fn route_close(error: RouteError) -> CloseSpec {
    match error {
        RouteError::RemoteAccessOff => CloseSpec::new(4403, "REMOTE_ACCESS_OFF"),
        RouteError::Offline | RouteError::InstanceGone | RouteError::NotFound => {
            CloseSpec::new(4404, "REMOTE_TARGET_OFFLINE")
        }
        _ => UPSTREAM,
    }
}

#[allow(clippy::too_many_arguments)]
async fn serve(
    state: AppState,
    registry: Arc<Inner>,
    mut browser: WebSocket,
    browser_session: SessionWatch,
    arrival: DesktopArrival,
    hello: crate::desktop::DesktopHello,
    target_expires_at: i64,
) {
    let DesktopArrival {
        info,
        mut peer,
        target_ticket,
        server_grant,
        protocol,
    } = arrival;
    let close_timeout = registry.timings().close_timeout;
    let close_tx = info.close_tx.clone();
    let mut close_rx = close_tx.subscribe();
    let offer = LinkOffer {
        link_id: info.link_id,
        requester: OfferRequester {
            device_id: info.requester.device_id.clone(),
            instance_id: None,
            kind: RequesterKind::Server,
        },
        terminator: Terminator::Server,
        target: info.target.clone(),
        target_ticket,
        expires_at: target_expires_at,
    };
    if let Err(error) = registry.router().deliver_offer(offer) {
        decide(&close_tx, cmd(Some(route_close(error)), None, error.code()));
        return close_socket(&mut browser, route_close(error), close_timeout).await;
    }
    let mut pending = PendingInput::default();
    let arrival = guarded(
        &mut peer,
        &mut browser,
        &mut pending,
        &mut close_rx,
        &close_tx,
    )
    .await
    .and_then(Result::ok);
    let arrival = arrival.or_else(|| {
        peer.close();
        peer.try_recv().ok()
    });
    let Some(Arrival {
        socket: target_socket,
        session: target_session,
    }) = arrival
    else {
        // Still pending: the pending supervisor removes the link.
        let spec = close_rx.borrow().and_then(|cmd| cmd.requester);
        if let Some(spec) = spec {
            close_socket(&mut browser, spec, close_timeout).await;
        }
        return;
    };
    let started = Instant::now();
    tracing::info!(
        link_id = %info.link_id,
        requester_device_id = %info.requester.device_id,
        target_device_id = %info.target.device_id,
        "remote desktop bridge target connected"
    );
    audit(
        &state,
        &info.user_id,
        &info.requester.device_id,
        AUDIT_LINK_OPENED,
        info.link_id,
    )
    .await;
    let mut target = TargetLink {
        socket: target_socket,
        frames: LinkFrames::default(),
        send_window: 0,
    };
    let linked = Message::Text(info.linked_frame(Side::Target).to_string().into());
    if !matches!(
        timeout(close_timeout, target.socket.send(linked)).await,
        Ok(Ok(()))
    ) {
        decide(&close_tx, cmd(Some(UPSTREAM), None, "PEER_CLOSED"));
    }
    let sessions = [browser_session, target_session];
    let setup = setup(
        &registry,
        &info,
        &mut target,
        &mut browser,
        &mut pending,
        &mut close_rx,
        server_grant,
        &protocol,
        hello,
    )
    .await;
    if let Some((guacd, bridge, sound)) = setup {
        tracing::info!(link_id = %info.link_id, "remote desktop bridge established");
        audit(
            &state,
            &info.user_id,
            &info.requester.device_id,
            AUDIT_SERVER_DESKTOP_OPENED,
            info.link_id,
        )
        .await;
        run_bridge(
            &registry, &info, target, browser, guacd, bridge, pending, sessions, sound,
        )
        .await;
    } else {
        let cmd = close_tx.borrow().unwrap_or(upstream_failed("SETUP_FAILED"));
        let (mut target_sink, _) = target.socket.split();
        let mut seq = target.frames.next_seq(Side::Requester);
        let mut browser = browser;
        tokio::join!(
            close_target(&mut target_sink, &mut seq, cmd.target, close_timeout),
            async {
                if let Some(spec) = cmd.requester {
                    close_socket(&mut browser, spec, close_timeout).await;
                }
            },
        );
        drop(sessions);
    }
    let cmd = close_tx.borrow().unwrap_or(upstream_failed("SETUP_FAILED"));
    socket::finish(&state, &registry, &info, cmd, started).await;
}

/// `server_open`, OPEN, ACCEPT, the one-shot listener and guacd. Returns the
/// guacd connection, the accepted bridge connection and whether the session
/// carries sound.
#[allow(clippy::too_many_arguments)]
async fn setup(
    registry: &Inner,
    info: &LinkInfo,
    target: &mut TargetLink,
    browser: &mut WebSocket,
    pending: &mut PendingInput,
    close_rx: &mut watch::Receiver<Option<CloseCmd>>,
    server_grant: Zeroizing<String>,
    protocol: &str,
    hello: crate::desktop::DesktopHello,
) -> Option<(TcpStream, TcpStream, bool)> {
    let close_tx = info.close_tx.clone();
    let fail = |command: CloseCmd| {
        decide(&close_tx, command);
        None
    };
    // HELLO server_open: JCS with keys in order; every value is plain ASCII.
    let server_open = Zeroizing::new(format!(
        "{{\"link_id\":\"{}\",\"msg\":\"server_open\",\"on_behalf_of\":\"{}\",\"protocol\":\"{}\",\"token\":\"{}\",\"v\":1}}",
        info.link_id,
        info.requester.device_id,
        protocol,
        server_grant.as_str(),
    ));
    drop(server_grant);
    let sent = guarded(
        target.send(FrameType::Hello, 0, server_open.as_bytes()),
        browser,
        pending,
        close_rx,
        &close_tx,
    )
    .await?;
    drop(server_open);
    if !sent {
        return fail(cmd(Some(UPSTREAM), None, "PEER_CLOSED"));
    }
    let reply = guarded(
        timeout(SERVER_OK_TIMEOUT, target.receive()),
        browser,
        pending,
        close_rx,
        &close_tx,
    )
    .await?;
    match reply {
        Err(_) => {
            return fail(cmd(
                Some(CloseSpec::new(4408, "TIMEOUT")),
                Some(CloseSpec::new(4408, "TIMEOUT")),
                "SERVER_OK_TIMEOUT",
            ));
        }
        Ok(Received::Closed(code, after)) => return fail(target_closed(code, after)),
        Ok(Received::Violation) => return fail(target_violation()),
        Ok(Received::Frame(header, body)) => {
            let message = (header.frame_type == FrameType::Hello)
                .then(|| serde_json::from_slice::<serde_json::Value>(&body).ok())
                .flatten()
                .and_then(|value| {
                    value
                        .get("msg")
                        .and_then(|msg| msg.as_str())
                        .map(str::to_owned)
                });
            match message.as_deref() {
                Some("server_ok") => {}
                Some("reject") => {
                    return fail(cmd(
                        Some(CloseSpec::new(4403, "SERVER_GRANT_INVALID")),
                        Some(CloseSpec::new(4403, "SERVER_GRANT_INVALID")),
                        "SERVER_GRANT_INVALID",
                    ));
                }
                _ => return fail(target_violation()),
            }
        }
    }
    let open = format!("{{\"kind\":\"egress.tcp\",\"window\":{BRIDGE_WINDOW}}}");
    let sent = guarded(
        target.send(FrameType::Open, 1, open.as_bytes()),
        browser,
        pending,
        close_rx,
        &close_tx,
    )
    .await?;
    if !sent {
        return fail(cmd(Some(UPSTREAM), None, "PEER_CLOSED"));
    }
    let reply = guarded(
        timeout(ACCEPT_TIMEOUT, target.receive()),
        browser,
        pending,
        close_rx,
        &close_tx,
    )
    .await?;
    let send_window = match reply {
        Err(_) => return fail(upstream_failed("ACCEPT_TIMEOUT")),
        Ok(Received::Closed(code, after)) => return fail(target_closed(code, after)),
        Ok(Received::Violation) => return fail(target_violation()),
        Ok(Received::Frame(header, _)) if header.frame_type == FrameType::Reject => {
            return fail(upstream_failed("EGRESS_REJECTED"));
        }
        Ok(Received::Frame(header, body))
            if header.frame_type == FrameType::Accept && header.channel_id == 1 =>
        {
            let window = serde_json::from_slice::<serde_json::Value>(&body)
                .ok()
                .and_then(|value| value.get("window").and_then(|window| window.as_i64()))
                .filter(|window| (4096..=MAX_SEND_CREDIT).contains(window));
            match window {
                Some(window) => window,
                None => return fail(target_violation()),
            }
        }
        Ok(Received::Frame(..)) => return fail(target_violation()),
    };
    // Only now: the one-shot listener on the bridge address.
    let (Some(bridge_ip), Some(guacd_address)) =
        (registry.bridge_address(), registry.guacd_address())
    else {
        return fail(upstream_failed("BRIDGE_UNAVAILABLE"));
    };
    let listener = match TcpListener::bind(SocketAddr::new(bridge_ip, 0)).await {
        Ok(listener) => listener,
        Err(_) => return fail(upstream_failed("BRIDGE_UNAVAILABLE")),
    };
    let listening = ListenerCount::new(registry.bridge_listeners());
    let Ok(listener_port) = listener.local_addr().map(|address| address.port()) else {
        return fail(upstream_failed("BRIDGE_UNAVAILABLE"));
    };
    let guacd = guarded(
        timeout(GUACD_TIMEOUT, TcpStream::connect(guacd_address)),
        browser,
        pending,
        close_rx,
        &close_tx,
    )
    .await?;
    let Ok(Ok(mut guacd)) = guacd else {
        return fail(upstream_failed("GUACD_UNAVAILABLE"));
    };
    let guacd_ip = match (guacd.local_addr(), guacd.peer_addr()) {
        (Ok(local), Ok(peer)) if canonical(local.ip()) == canonical(bridge_ip) => {
            canonical(peer.ip())
        }
        // The route to guacd changed since startup: the floor would not
        // cover this listener, so it is not used.
        _ => return fail(upstream_failed("BRIDGE_ADDRESS_CHANGED")),
    };
    let _ = guacd.set_nodelay(true);
    let handshake = guarded(
        timeout(
            GUACD_TIMEOUT,
            crate::desktop::handshake(&mut guacd, hello, bridge_ip, listener_port),
        ),
        browser,
        pending,
        close_rx,
        &close_tx,
    )
    .await?;
    let Ok(Ok(sound)) = handshake else {
        return fail(upstream_failed("GUACD_HANDSHAKE"));
    };
    let accepted = guarded(
        timeout(BRIDGE_ACCEPT_TIMEOUT, listener.accept()),
        browser,
        pending,
        close_rx,
        &close_tx,
    )
    .await;
    // Closed right after the first accept, whatever its outcome.
    drop(listener);
    drop(listening);
    let bridge = match accepted? {
        Ok(Ok((stream, peer))) if canonical(peer.ip()) == guacd_ip => stream,
        Ok(Ok(_)) => {
            tracing::warn!(link_id = %info.link_id, "remote desktop bridge refused a connection from another address");
            return fail(upstream_failed("BRIDGE_PEER_REFUSED"));
        }
        _ => return fail(upstream_failed("BRIDGE_ACCEPT_TIMEOUT")),
    };
    let _ = bridge.set_nodelay(true);
    target.send_window = send_window;
    Some((guacd, bridge, sound))
}

fn canonical(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V6(v6) => v6.to_ipv4_mapped().map(IpAddr::V4).unwrap_or(ip),
        other => other,
    }
}

/// The target socket's sink with this side's `seq` and channel state.
struct TargetWriter<Si> {
    sink: Si,
    frames: Arc<Mutex<LinkFrames>>,
}

impl<Si> TargetWriter<Si>
where
    Si: Sink<Message, Error = axum::Error> + Unpin,
{
    async fn send(
        &mut self,
        frame_type: FrameType,
        channel_id: u32,
        body: &[u8],
        within: Duration,
    ) -> bool {
        let message = {
            let mut frames = self
                .frames
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let header = Header {
                frame_type,
                channel_id,
                seq: frames.next_seq(Side::Requester),
            };
            if frames.accept(Side::Requester, &header).is_err() {
                return false;
            }
            Message::Binary(Bytes::from(frame::encode(header, body)))
        };
        matches!(timeout(within, self.sink.send(message)).await, Ok(Ok(())))
    }
}

async fn close_target<Si>(sink: &mut Si, seq: &mut u64, spec: Option<CloseSpec>, within: Duration)
where
    Si: Sink<Message, Error = axum::Error> + Unpin,
{
    let Some(spec) = spec else {
        let _ = timeout(within, sink.flush()).await;
        return;
    };
    if spec.code == 1000 {
        // The server ends its side of the link like a requester would.
        let header = Header {
            frame_type: FrameType::LinkClose,
            channel_id: 0,
            seq: *seq,
        };
        *seq += 1;
        let body = br#"{"code":"LINK_CLOSED"}"#;
        let _ = timeout(
            within,
            sink.send(Message::Binary(Bytes::from(frame::encode(header, body)))),
        )
        .await;
    }
    pump::send_close(sink, Some(spec), within).await;
}

/// Send credit on channel 1 granted by the target.
struct Credit {
    available: Mutex<i64>,
    changed: Notify,
}

#[allow(clippy::too_many_arguments)]
async fn run_bridge(
    registry: &Inner,
    info: &LinkInfo,
    target: TargetLink,
    browser: WebSocket,
    guacd: TcpStream,
    bridge: TcpStream,
    pending: PendingInput,
    mut sessions: [SessionWatch; 2],
    sound: bool,
) {
    let sound = sound.then(|| Mutex::new(crate::desktop_sound::SoundShedder::default()));
    let timings = registry.timings();
    let close_tx = info.close_tx.clone();
    let TargetLink {
        socket: target_socket,
        frames,
        send_window,
    } = target;
    let frames = Arc::new(Mutex::new(frames));
    let (target_sink, mut target_stream) = target_socket.split();
    let writer = tokio::sync::Mutex::new(TargetWriter {
        sink: target_sink,
        frames: frames.clone(),
    });
    let (mut browser_sink, mut browser_stream) = browser.split();
    let (mut guacd_read, mut guacd_write) = guacd.into_split();
    let (mut bridge_read, mut bridge_write) = bridge.into_split();
    let credit = Credit {
        available: Mutex::new(send_window),
        changed: Notify::new(),
    };
    let target_seen = Mutex::new(Instant::now());
    let linked_at = Instant::now();
    let counters = info.counters.clone();
    let bytes_total = registry.bytes_total();
    let account = |to_target: bool, bytes: usize| -> bool {
        let bytes = bytes as u64;
        if to_target {
            counters.to_target.fetch_add(bytes, Ordering::Relaxed);
        } else {
            counters.to_requester.fetch_add(bytes, Ordering::Relaxed);
        }
        bytes_total.fetch_add(bytes, Ordering::Relaxed);
        counters.total() <= MAX_LINK_BYTES
    };
    counters.channels_open.store(1, Ordering::Relaxed);

    // Browser → guacd, filtered by `desktop::valid_input`.
    let browser_to_guacd = async {
        let mut close = close_tx.subscribe();
        for message in pending.messages {
            if !write_tcp(
                &mut guacd_write,
                &message,
                &mut close,
                &close_tx,
                timings.write_timeout,
            )
            .await
            {
                return;
            }
        }
        loop {
            let message = tokio::select! {
                biased;
                _ = closed(&mut close) => return,
                message = browser_stream.next() => message,
            };
            match message {
                Some(Ok(Message::Binary(bytes))) => {
                    if !crate::desktop::valid_input(&bytes) {
                        decide(
                            &close_tx,
                            cmd(Some(BROWSER_PROTOCOL), Some(NORMAL), "BROWSER_PROTOCOL"),
                        );
                        return;
                    }
                    if !write_tcp(
                        &mut guacd_write,
                        &bytes,
                        &mut close,
                        &close_tx,
                        timings.write_timeout,
                    )
                    .await
                    {
                        return;
                    }
                }
                Some(Ok(Message::Pong(payload))) => {
                    if let Some(sound) = &sound {
                        sound
                            .lock()
                            .unwrap_or_else(|poisoned| poisoned.into_inner())
                            .pong(&payload, std::time::Instant::now());
                    }
                }
                Some(Ok(Message::Ping(_))) => {}
                Some(Ok(Message::Close(_))) | None | Some(Err(_)) => {
                    decide(&close_tx, cmd(None, Some(NORMAL), "LINK_CLOSED"));
                    return;
                }
                Some(Ok(_)) => {
                    decide(
                        &close_tx,
                        cmd(Some(BROWSER_PROTOCOL), Some(NORMAL), "BROWSER_PROTOCOL"),
                    );
                    return;
                }
            }
        }
    };

    // guacd → browser.
    let guacd_to_browser = async {
        let mut close = close_tx.subscribe();
        let mut buffer = vec![0_u8; TCP_READ_BUFFER];
        loop {
            let read = tokio::select! {
                biased;
                _ = closed(&mut close) => return,
                read = guacd_read.read(&mut buffer) => read,
            };
            let count = match read {
                Ok(0) | Err(_) => {
                    decide(&close_tx, cmd(Some(NORMAL), Some(NORMAL), "LINK_CLOSED"));
                    return;
                }
                Ok(count) => count,
            };
            let (ping, data) = match &sound {
                Some(sound) => {
                    let mut sound = sound
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    let now = std::time::Instant::now();
                    let data = sound.filter(&buffer[..count], now);
                    (sound.ping_due(now), Bytes::from(data))
                }
                None => (None, Bytes::copy_from_slice(&buffer[..count])),
            };
            // Nothing is left while sound is dropped or incomplete.
            if ping.is_none() && data.is_empty() {
                continue;
            }
            let send = async {
                if let Some(ping) = ping {
                    browser_sink
                        .feed(Message::Ping(Bytes::copy_from_slice(&ping)))
                        .await?;
                }
                if !data.is_empty() {
                    browser_sink.feed(Message::Binary(data)).await?;
                }
                browser_sink.flush().await
            };
            let sent = tokio::select! {
                biased;
                _ = closed(&mut close) => return,
                sent = timeout(timings.write_timeout, send) => sent,
            };
            match sent {
                Ok(Ok(())) => {}
                Ok(Err(_)) => {
                    decide(&close_tx, cmd(None, Some(NORMAL), "LINK_CLOSED"));
                    return;
                }
                Err(_) => {
                    decide(&close_tx, CloseCmd::both(4408, "WRITE_TIMEOUT"));
                    return;
                }
            }
        }
    };

    // Bridge connection → channel 1 DATA, within the target's credit.
    let bridge_to_target = async {
        let mut close = close_tx.subscribe();
        let mut buffer = vec![0_u8; MAX_PAYLOAD];
        loop {
            let available = loop {
                let changed = credit.changed.notified();
                let available = *credit
                    .available
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                if available > 0 {
                    break available;
                }
                tokio::select! {
                    biased;
                    _ = closed(&mut close) => return,
                    _ = changed => {}
                }
            };
            let limit = (available as usize).min(MAX_PAYLOAD);
            let read = tokio::select! {
                biased;
                _ = closed(&mut close) => return,
                read = bridge_read.read(&mut buffer[..limit]) => read,
            };
            match read {
                Ok(0) | Err(_) => {
                    // The RDP/VNC connection from guacd ended its direction.
                    let sent = writer
                        .lock()
                        .await
                        .send(FrameType::Ctrl, 1, br#"{"t":"eof"}"#, timings.write_timeout)
                        .await;
                    if !sent {
                        decide(&close_tx, cmd(Some(UPSTREAM), None, "PEER_CLOSED"));
                    }
                    // guacd notices the end through its own connection.
                    closed(&mut close).await;
                    return;
                }
                Ok(count) => {
                    *credit
                        .available
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner()) -= count as i64;
                    let frame_bytes = frame::HEADER_LEN + count;
                    let send = async {
                        writer
                            .lock()
                            .await
                            .send(FrameType::Data, 1, &buffer[..count], timings.write_timeout)
                            .await
                    };
                    let sent = tokio::select! {
                        biased;
                        _ = closed(&mut close) => return,
                        sent = send => sent,
                    };
                    if !sent {
                        decide(&close_tx, CloseCmd::both(4408, "WRITE_TIMEOUT"));
                        return;
                    }
                    if !account(true, frame_bytes) {
                        decide(&close_tx, CloseCmd::both(4429, "BYTES"));
                        return;
                    }
                }
            }
        }
    };

    // Target → bridge connection, returning credit after each write.
    let target_to_bridge = async {
        let mut close = close_tx.subscribe();
        let mut receive_window = i64::from(BRIDGE_WINDOW);
        let mut link_closed = false;
        loop {
            let message = tokio::select! {
                biased;
                _ = closed(&mut close) => return,
                message = target_stream.next() => message,
            };
            *target_seen
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner()) = Instant::now();
            let bytes = match message {
                None | Some(Err(_)) => {
                    decide(&close_tx, target_closed(None, link_closed));
                    return;
                }
                Some(Ok(Message::Close(frame))) => {
                    decide(
                        &close_tx,
                        target_closed(frame.map(|frame| frame.code), link_closed),
                    );
                    return;
                }
                Some(Ok(Message::Ping(_) | Message::Pong(_))) => continue,
                Some(Ok(Message::Text(_))) => {
                    decide(&close_tx, target_violation());
                    return;
                }
                Some(Ok(Message::Binary(bytes))) => bytes,
            };
            if bytes.len() > MAX_MESSAGE {
                decide(&close_tx, target_violation());
                return;
            }
            let Ok((header, body)) = frame::parse(&bytes) else {
                decide(&close_tx, target_violation());
                return;
            };
            let accepted = frames
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .accept(Side::Target, &header);
            if accepted.is_err() || (link_closed && header.frame_type != FrameType::LinkClose) {
                decide(&close_tx, target_violation());
                return;
            }
            if !account(false, bytes.len()) {
                decide(&close_tx, CloseCmd::both(4429, "BYTES"));
                return;
            }
            match (header.frame_type, header.channel_id) {
                (FrameType::Data, 1) => {
                    receive_window -= body.len() as i64;
                    if body.is_empty() || body.len() > MAX_PAYLOAD || receive_window < 0 {
                        decide(&close_tx, target_violation());
                        return;
                    }
                    if !write_tcp(
                        &mut bridge_write,
                        body,
                        &mut close,
                        &close_tx,
                        timings.write_timeout,
                    )
                    .await
                    {
                        return;
                    }
                    let increment = (body.len() as u32).to_be_bytes();
                    let send = async {
                        writer
                            .lock()
                            .await
                            .send(FrameType::Window, 1, &increment, timings.write_timeout)
                            .await
                    };
                    let sent = tokio::select! {
                        biased;
                        _ = closed(&mut close) => return,
                        sent = send => sent,
                    };
                    if !sent {
                        decide(&close_tx, CloseCmd::both(4408, "WRITE_TIMEOUT"));
                        return;
                    }
                    receive_window += body.len() as i64;
                }
                (FrameType::Window, 1) => {
                    let increment = <[u8; 4]>::try_from(body).ok().map(u32::from_be_bytes);
                    let Some(increment) =
                        increment.filter(|value| (1..=0x7FFF_FFFF).contains(value))
                    else {
                        decide(&close_tx, target_violation());
                        return;
                    };
                    let mut available = credit
                        .available
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    *available += i64::from(increment);
                    if *available > MAX_SEND_CREDIT {
                        drop(available);
                        decide(&close_tx, target_violation());
                        return;
                    }
                    drop(available);
                    credit.changed.notify_waiters();
                }
                (FrameType::Ctrl, 1) => {
                    let eof = serde_json::from_slice::<serde_json::Value>(body)
                        .ok()
                        .is_some_and(|value| {
                            value.get("t").and_then(|t| t.as_str()) == Some("eof")
                        });
                    if eof {
                        let _ = timeout(timings.write_timeout, bridge_write.shutdown()).await;
                    }
                }
                (FrameType::Close, 1) => {
                    let code = serde_json::from_slice::<serde_json::Value>(body)
                        .ok()
                        .and_then(|value| {
                            value
                                .get("code")
                                .and_then(|code| code.as_str())
                                .map(str::to_owned)
                        });
                    let normal = matches!(code.as_deref(), Some("eof" | "closed"));
                    let _ = writer
                        .lock()
                        .await
                        .send(
                            FrameType::Close,
                            1,
                            br#"{"code":"closed"}"#,
                            timings.write_timeout,
                        )
                        .await;
                    counters.channels_open.store(0, Ordering::Relaxed);
                    decide(
                        &close_tx,
                        cmd(
                            Some(if normal { NORMAL } else { UPSTREAM }),
                            Some(NORMAL),
                            "CHANNEL_CLOSED",
                        ),
                    );
                    return;
                }
                (FrameType::Ping, 0) => {
                    let body = body.to_vec();
                    let _ = writer
                        .lock()
                        .await
                        .send(FrameType::Pong, 0, &body, timings.write_timeout)
                        .await;
                }
                (FrameType::Pong, 0) => {}
                (FrameType::LinkClose, 0) => link_closed = true,
                // Channel-0 CTRL and anything else: §10.6.
                _ => {
                    decide(&close_tx, target_violation());
                    return;
                }
            }
        }
    };

    // Liveness, lifetime and the bound login sessions.
    let monitor = async {
        let mut close = close_tx.subscribe();
        let mut ping = interval_at(linked_at + timings.ping_interval, timings.ping_interval);
        ping.set_missed_tick_behavior(MissedTickBehavior::Delay);
        let [browser_session, target_session] = &mut sessions;
        if *browser_session.revoked.borrow() || *target_session.revoked.borrow() {
            decide(&close_tx, CloseCmd::both(4401, "SESSION_INVALID"));
            return;
        }
        let mut browser_open = true;
        let mut target_open = true;
        loop {
            let seen = *target_seen
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            let pong_deadline = seen + timings.pong_timeout;
            let lifetime = linked_at + timings.lifetime;
            tokio::select! {
                biased;
                _ = closed(&mut close) => return,
                changed = browser_session.revoked.changed(), if browser_open => {
                    if changed.is_err() {
                        browser_open = false;
                    } else if *browser_session.revoked.borrow() {
                        decide(&close_tx, CloseCmd::both(4401, "SESSION_INVALID"));
                        return;
                    }
                }
                changed = target_session.revoked.changed(), if target_open => {
                    if changed.is_err() {
                        target_open = false;
                    } else if *target_session.revoked.borrow() {
                        decide(&close_tx, CloseCmd::both(4401, "SESSION_INVALID"));
                        return;
                    }
                }
                _ = sleep_until(lifetime) => {
                    decide(&close_tx, CloseCmd::both(4408, "LIFETIME"));
                    return;
                }
                _ = sleep_until(pong_deadline) => {
                    if *target_seen.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) + timings.pong_timeout <= Instant::now() {
                        decide(&close_tx, cmd(Some(UPSTREAM), Some(CloseSpec::new(4408, "PONG_TIMEOUT")), "PONG_TIMEOUT"));
                        return;
                    }
                }
                _ = ping.tick() => {
                    let mut writer = writer.lock().await;
                    if !matches!(
                        timeout(timings.write_timeout, writer.sink.send(Message::Ping(Bytes::new()))).await,
                        Ok(Ok(()))
                    ) {
                        decide(&close_tx, CloseCmd::both(4408, "WRITE_TIMEOUT"));
                        return;
                    }
                }
            }
        }
    };

    tokio::join!(
        browser_to_guacd,
        guacd_to_browser,
        bridge_to_target,
        target_to_bridge,
        monitor
    );
    let cmd = close_tx.borrow().unwrap_or(upstream_failed("INTERNAL"));
    let close_timeout = timings.close_timeout;
    let mut writer = writer.into_inner();
    let mut seq = frames
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .next_seq(Side::Requester);
    tokio::join!(
        close_target(&mut writer.sink, &mut seq, cmd.target, close_timeout),
        pump::send_close(&mut browser_sink, cmd.requester, close_timeout),
        async {
            let _ = timeout(close_timeout, guacd_write.shutdown()).await;
            let _ = timeout(close_timeout, bridge_write.shutdown()).await;
        },
    );
    counters.channels_open.store(0, Ordering::Relaxed);
}

/// Awaited TCP write that gives way to a close decision.
async fn write_tcp<W>(
    writer: &mut W,
    bytes: &[u8],
    close: &mut watch::Receiver<Option<CloseCmd>>,
    close_tx: &watch::Sender<Option<CloseCmd>>,
    within: Duration,
) -> bool
where
    W: AsyncWrite + Unpin,
{
    let written = tokio::select! {
        biased;
        _ = closed(close) => return false,
        written = timeout(within, writer.write_all(bytes)) => written,
    };
    match written {
        Ok(Ok(())) => true,
        Ok(Err(_)) => {
            decide(close_tx, upstream_failed("UPSTREAM_CLOSED"));
            false
        }
        Err(_) => {
            decide(close_tx, CloseCmd::both(4408, "WRITE_TIMEOUT"));
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remote_link_desktop_hello_check_mirrors_the_gateway_limits() {
        assert_eq!(
            HelloCheck::parse(
                r#"{"protocol":"rdp","username":"u","password":"p","width":1280,"height":800}"#
            ),
            Some("rdp".into())
        );
        assert_eq!(
            HelloCheck::parse(r#"{"protocol":"vnc"}"#),
            Some("vnc".into())
        );
        for bad in [
            r#"{"protocol":"ssh"}"#,
            r#"{"protocol":"vnc","certificate_sha256":"00"}"#,
            r#"{"protocol":"rdp","width":100}"#,
            r#"{"protocol":"rdp","height":5000}"#,
            r#"{"protocol":"rdp","username":"a\u0000b"}"#,
            r#"{"width":1280}"#,
            "not json",
        ] {
            assert_eq!(HelloCheck::parse(bad), None, "{bad}");
        }
    }

    #[test]
    fn remote_link_desktop_target_close_maps_to_browser_codes() {
        assert_eq!(target_closed(Some(1000), true).requester, Some(NORMAL));
        assert_eq!(
            target_closed(Some(4403), true)
                .requester
                .map(|spec| spec.code),
            Some(4403)
        );
        assert_eq!(target_closed(Some(4403), false).requester, Some(UPSTREAM));
        assert_eq!(target_closed(None, false).requester, Some(UPSTREAM));
        assert_eq!(target_closed(Some(4500), true).requester, Some(UPSTREAM));
        assert_eq!(target_closed(Some(1000), true).target, None);
    }
}
