//! Account-owned SSH PTYs. Browser/device sockets are attachments only: EOF,
//! logout and application teardown never send EOF to the remote shell.
use crate::{ApiError, AppState, auth::AuthUser};
use axum::{
    Json,
    body::Bytes,
    extract::{
        Path, State, WebSocketUpgrade,
        ws::{Message, WebSocket},
    },
    http::{HeaderMap, StatusCode, header::ORIGIN},
    response::IntoResponse,
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use rand::RngCore;
use russh::{
    ChannelMsg, client,
    keys::{PrivateKeyWithHashAlg, PublicKeyOrCertificate},
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    sync::{Semaphore, broadcast, mpsc, watch},
    time::{Instant, timeout},
};
use zeroize::Zeroize;

const MAX_SESSIONS: usize = 128;
const MAX_PER_USER: usize = 32;
const MAX_INPUT: usize = 16 * 1024;
const IO_TIMEOUT: Duration = Duration::from_secs(10);
const SESSION_ENDED_FRAME: &str = "{\"type\":\"ended\"}";
const REMOVED_FRAME: &str = "{\"type\":\"removed\"}";
/// How long a join or control request waits for the starter.
const REQUEST_SECONDS: u64 = 60;
const MAX_PENDING_JOINS: usize = 8;
/// Guest attachments never use the starter's eight device slots.
const MAX_GUEST_SOCKETS: usize = 8;
const MAX_SOCKETS_PER_GUEST: usize = 2;
/// An approval nobody used lapses; one that was used survives a reconnect.
const UNUSED_APPROVAL: Duration = Duration::from_secs(60);
const RECONNECT_GRACE: Duration = Duration::from_secs(10 * 60);
/// Queue room a guest must leave free, so the starter can always type.
const RESERVED_COMMANDS: usize = 32;

#[derive(Clone)]
pub(crate) struct CloudSshState {
    rooms: Arc<Mutex<HashMap<String, Arc<Room>>>>,
    tickets: Arc<Mutex<HashMap<String, Ticket>>>,
    slots: Arc<Semaphore>,
    sockets: Arc<Semaphore>,
}
impl Default for CloudSshState {
    fn default() -> Self {
        Self {
            rooms: Default::default(),
            tickets: Default::default(),
            slots: Arc::new(Semaphore::new(MAX_SESSIONS)),
            sockets: Arc::new(Semaphore::new(256)),
        }
    }
}
struct Room {
    id: String,
    user_id: String,
    vault_id: String,
    host_id: String,
    host_name: String,
    window_name: String,
    created_at: String,
    screen: Mutex<Screen>,
    events: broadcast::Sender<Arc<str>>,
    commands: mpsc::Sender<Command>,
    stop: watch::Sender<bool>,
    attachments: Arc<Semaphore>,
    /// Attachments of the starter only, oldest first.
    peers: Mutex<Vec<String>>,
    collab: Mutex<Collab>,
}
struct Screen {
    parser: vt100::Parser,
    pending: PendingSequence,
    running: bool,
    sequence: u64,
}
// A snapshot must also reproduce an incomplete UTF-8 character or escape
// sequence at an SSH packet boundary before live output resumes.
#[derive(Default)]
struct PendingSequence {
    bytes: Vec<u8>,
    state: u8,
    utf8_left: u8,
}
impl PendingSequence {
    fn process(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            self.byte(byte);
        }
    }
    fn clear(&mut self) {
        self.bytes.clear();
        self.state = 0;
        self.utf8_left = 0;
    }
    fn byte(&mut self, byte: u8) {
        if self.state == 0 {
            match byte {
                0x1b => {
                    self.state = 1;
                    self.bytes.push(byte);
                }
                0xc2..=0xdf => {
                    self.state = 6;
                    self.utf8_left = 1;
                    self.bytes.push(byte);
                }
                0xe0..=0xef => {
                    self.state = 6;
                    self.utf8_left = 2;
                    self.bytes.push(byte);
                }
                0xf0..=0xf4 => {
                    self.state = 6;
                    self.utf8_left = 3;
                    self.bytes.push(byte);
                }
                _ => {}
            }
            return;
        }
        // Remote-controlled OSC/DCS strings cannot grow retained memory
        // without bound. Oversized control strings are not restored.
        if self.bytes.len() < 16 * 1024 {
            self.bytes.push(byte);
        }
        match self.state {
            1 => match byte {
                b'[' => self.state = 2,
                b']' | b'P' | b'X' | b'^' | b'_' => self.state = 3,
                0x20..=0x2f => self.state = 5,
                0x1b => {
                    self.bytes.clear();
                    self.bytes.push(byte);
                }
                _ => self.clear(),
            },
            2 | 5 => {
                if byte == 0x1b {
                    self.clear();
                    self.byte(byte);
                } else if (0x40..=0x7e).contains(&byte)
                    || (self.state == 5 && (0x30..=0x7e).contains(&byte))
                {
                    self.clear();
                }
            }
            3 => {
                if byte == 7 {
                    self.clear();
                } else if byte == 0x1b {
                    self.state = 4;
                }
            }
            4 => {
                if byte == b'\\' {
                    self.clear();
                } else {
                    self.state = 3;
                }
            }
            6 => {
                if byte & 0xc0 == 0x80 {
                    self.utf8_left -= 1;
                    if self.utf8_left == 0 {
                        self.clear();
                    }
                } else {
                    self.clear();
                    self.byte(byte);
                }
            }
            _ => self.clear(),
        }
    }
}
impl Screen {
    fn snapshot_bytes(&self) -> Vec<u8> {
        let mut bytes = Vec::new();
        if self.parser.screen().alternate_screen() {
            // Restore the normal buffer first so leaving vim/top after a
            // rejoin reveals the original shell, rather than the app screen.
            let (rows, columns) = self.parser.screen().size();
            let mut normal = vt100::Parser::new(rows, columns, 0);
            *normal.screen_mut() = self.parser.screen().clone();
            normal.process(b"\x1b[?1049l");
            bytes.extend(normal.screen().state_formatted());
            bytes.extend(b"\x1b[?1049h");
        }
        bytes.extend(self.parser.screen().state_formatted());
        if self.pending.bytes.len() < 16 * 1024 {
            bytes.extend(&self.pending.bytes);
        }
        bytes
    }
}
struct Ticket {
    user: AuthUser,
    room: Arc<Room>,
    collaboration: bool,
    expires: Instant,
}
enum Command {
    Input(Vec<u8>),
    Resize(u16, u16),
}

pub(crate) fn available(state: &AppState) -> bool {
    !state.pg_sync_only
        && state.cloud.config.cloud_ssh_enabled
        && state.cloud.config.config_errors.is_empty()
        && state.config.public_origin.is_some()
}
fn enabled(state: &AppState) -> Result<(), ApiError> {
    if available(state) {
        Ok(())
    } else {
        Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "CLOUD_SSH_DISABLED",
            "cloud SSH is not enabled",
        ))
    }
}
fn busy() -> ApiError {
    ApiError::new(
        StatusCode::TOO_MANY_REQUESTS,
        "CLOUD_SSH_BUSY",
        "cloud SSH capacity is full",
    )
}
fn ssh_error() -> ApiError {
    ApiError::new(
        StatusCode::BAD_GATEWAY,
        "CLOUD_SSH_FAILED",
        "cloud SSH connection or authentication failed",
    )
}
async fn authorize(
    state: &AppState,
    headers: &HeaderMap,
    vault: &str,
) -> Result<AuthUser, ApiError> {
    enabled(state)?;
    let user = crate::current_user(state, headers).await?;
    crate::require_vault(state, &user.user_id, vault, true).await?;
    Ok(user)
}
async fn revalidate(state: &AppState, user: &AuthUser, vault: &str) -> Result<(), ApiError> {
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_collaboration_session_tx(
        &mut tx,
        &user.session_id,
        &user.user_id,
        &user.device_id,
    )
    .await?;
    crate::require_vault_write_tx(&mut tx, &user.user_id, vault).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(())
}
fn owned_room(
    state: &AppState,
    user: &AuthUser,
    vault: &str,
    id: &str,
) -> Result<Arc<Room>, ApiError> {
    state
        .cloud_ssh
        .rooms
        .lock()
        .map_err(ApiError::internal)?
        .get(id)
        .filter(|r| r.user_id == user.user_id && r.vault_id == vault && !*r.stop.borrow())
        .cloned()
        .ok_or_else(ApiError::not_found)
}
/// Who else is in a room. Lives and dies with the room, never persisted.
/// Never held across an await, and never together with the screen lock.
struct Collab {
    /// Set once the starter attaches a socket that understands collaboration.
    starter_username: String,
    starter_sockets: usize,
    /// The approved guest who types; `None` is the starter.
    controller: Option<String>,
    guests: HashMap<String, Guest>,
    requests: HashMap<String, Request>,
    serial: u64,
    changed: watch::Sender<u64>,
}
impl Default for Collab {
    fn default() -> Self {
        Self {
            starter_username: String::new(),
            starter_sockets: 0,
            controller: None,
            guests: HashMap::new(),
            requests: HashMap::new(),
            serial: 0,
            changed: watch::channel(0).0,
        }
    }
}
struct Guest {
    username: String,
    can_write: bool,
    /// Distinguishes this approval from an earlier, withdrawn one.
    serial: u64,
    sockets: usize,
    attached: bool,
    idle_since: Instant,
}
#[derive(Clone, Copy, PartialEq, Debug)]
enum Kind {
    Join,
    Control,
}
#[derive(Clone, Copy, PartialEq, Debug)]
enum Decision {
    Pending,
    Approved,
    Denied,
}
struct Request {
    user_id: String,
    username: String,
    kind: Kind,
    decision: Decision,
    serial: u64,
    expires: Instant,
    expires_at: String,
}
impl Collab {
    fn next_serial(&mut self) -> u64 {
        self.serial += 1;
        self.serial
    }
    fn touch(&self) {
        self.changed.send_modify(|version| *version += 1);
    }
    /// Drops requests nobody can still act on or ask about, and approvals
    /// that were not used in time.
    fn prune(&mut self) {
        let now = Instant::now();
        let mut changed = false;
        self.requests.retain(|_, request| {
            if request.expires > now {
                return true;
            }
            // A join record stays another minute, so its requester can still
            // read the answer (or that none came).
            if request.kind == Kind::Join {
                return request.expires + Duration::from_secs(REQUEST_SECONDS) > now;
            }
            changed = true;
            false
        });
        let before = self.guests.len();
        self.guests.retain(|_, guest| {
            guest.sockets > 0
                || guest.idle_since
                    + if guest.attached {
                        RECONNECT_GRACE
                    } else {
                        UNUSED_APPROVAL
                    }
                    > now
        });
        changed |= before != self.guests.len();
        if changed {
            self.touch();
        }
    }
    /// Returns the new controller's account when control actually moved.
    fn give_control(&mut self, guest: Option<String>, starter: &str) -> Option<String> {
        if self.controller == guest {
            return None;
        }
        self.controller = guest;
        if let Some(controller) = &self.controller {
            self.requests
                .retain(|_, r| !(r.kind == Kind::Control && &r.user_id == controller));
        }
        self.touch();
        Some(self.controller.clone().unwrap_or_else(|| starter.to_owned()))
    }
    fn add_guest(&mut self, user_id: &str, username: &str, can_write: bool) {
        let serial = self.next_serial();
        self.guests.insert(
            user_id.to_owned(),
            Guest {
                username: username.to_owned(),
                can_write,
                serial,
                sockets: 0,
                attached: false,
                idle_since: Instant::now(),
            },
        );
    }
    fn pending(&self) -> Vec<(&String, &Request)> {
        let now = Instant::now();
        let mut pending: Vec<_> = self
            .requests
            .iter()
            .filter(|(_, r)| r.decision == Decision::Pending && r.expires > now)
            .collect();
        pending.sort_by_key(|(_, r)| r.serial);
        pending
    }
    fn roster(&self, starter: &str) -> Vec<Value> {
        let mut roster = vec![json!({"user_id": starter, "username": self.starter_username,
            "starter": true, "can_control": true})];
        let mut guests: Vec<_> = self.guests.iter().filter(|(_, g)| g.sockets > 0).collect();
        guests.sort_by_key(|(_, g)| g.serial);
        roster.extend(guests.into_iter().map(|(user_id, g)| {
            json!({"user_id": user_id, "username": g.username, "starter": false,
                "can_control": g.can_write})
        }));
        roster
    }
    fn frame(&self, starter: &str, you: &str) -> String {
        let mut frame = json!({"type": "participants",
            "controller": self.controller.as_deref().unwrap_or(starter), "you": you,
            "participants": self.roster(starter)});
        if you == starter {
            frame["requests"] = self
                .pending()
                .into_iter()
                .map(|(id, r)| {
                    json!({"request_id": id, "username": r.username,
                        "kind": if r.kind == Kind::Join {"join"} else {"control"}})
                })
                .collect();
        }
        frame.to_string()
    }
}

/// Vault audit of who joined and who typed. No terminal content, no host data.
async fn note(state: &AppState, room: &Room, action: &'static str, actor: Option<&str>, target: &str) {
    let mut entry = crate::cloud::AuditEntry::vault(&room.vault_id, action)
        .connection(&room.id)
        .detail(format!("user_id={target}"));
    if let Some(actor) = actor {
        entry = entry.actor(actor);
    }
    crate::cloud::audit(state, entry, crate::cloud::now_epoch()).await;
}

async fn give_control(state: &AppState, room: &Room, guest: Option<String>, actor: Option<&str>) {
    let moved = room.collab.lock().unwrap().give_control(guest, &room.user_id);
    if let Some(target) = moved {
        note(state, room, "cloud_ssh.control_changed", actor, &target).await;
    }
}

/// Withdraws a guest's approval: their sockets close, their tickets die.
async fn remove_guest(state: &AppState, room: &Room, user_id: &str, actor: Option<&str>) {
    let moved = {
        let mut collab = room.collab.lock().unwrap();
        if collab.guests.remove(user_id).is_none() {
            return;
        }
        collab.requests.retain(|_, r| r.user_id != user_id);
        let moved = if collab.controller.as_deref() == Some(user_id) {
            collab.give_control(None, &room.user_id)
        } else {
            None
        };
        collab.touch();
        moved
    };
    drop_tickets(state, &room.id, user_id);
    note(state, room, "cloud_ssh.removed", actor, user_id).await;
    if let Some(target) = moved {
        note(state, room, "cloud_ssh.control_changed", actor, &target).await;
    }
}

fn drop_tickets(state: &AppState, room_id: &str, user_id: &str) {
    state
        .cloud_ssh
        .tickets
        .lock()
        .unwrap()
        .retain(|_, t| t.room.id != room_id || t.user.user_id != user_id);
}

/// Records what a guest may still do after their role was read.
async fn set_guest_write(state: &AppState, room: &Room, user_id: &str, can_write: bool) {
    let lost_control = {
        let mut collab = room.collab.lock().unwrap();
        let Some(guest) = collab.guests.get_mut(user_id) else {
            return;
        };
        if guest.can_write != can_write {
            guest.can_write = can_write;
            collab.touch();
        }
        !can_write && collab.controller.as_deref() == Some(user_id)
    };
    if lost_control {
        give_control(state, room, None, None).await;
    }
}

/// Rechecks every approved guest, attached or not: no active membership ends
/// the approval, no write role ends control.
async fn sweep(state: &AppState, room: &Room) {
    let guests: Vec<String> = {
        let mut collab = room.collab.lock().unwrap();
        collab.prune();
        collab.guests.keys().cloned().collect()
    };
    for user_id in guests {
        match crate::require_vault(state, &user_id, &room.vault_id, false).await {
            Ok((role, ..)) => set_guest_write(state, room, &user_id, role != "viewer").await,
            Err(error) if error.status == StatusCode::NOT_FOUND => {
                remove_guest(state, room, &user_id, None).await;
            }
            // A transient database error proves nothing either way; each
            // socket's own recheck still fails closed.
            Err(_) => {}
        }
    }
}

enum Refused {
    /// Only this socket is no longer signed in (or the check itself failed).
    Socket,
    Membership,
    /// The login the guest types under is gone: the room must end.
    Starter,
}
/// One transaction over the guest's session and membership and the starter's
/// right to the Vault. Returns whether the guest may type.
async fn check_guest(state: &AppState, user: &AuthUser, room: &Room) -> Result<bool, Refused> {
    let mut tx = state.db.begin().await.map_err(|_| Refused::Socket)?;
    crate::require_active_collaboration_session_tx(
        &mut tx,
        &user.session_id,
        &user.user_id,
        &user.device_id,
    )
    .await
    .map_err(|_| Refused::Socket)?;
    let (role, ..) = crate::require_vault_read_tx(&mut tx, &user.user_id, &room.vault_id)
        .await
        .map_err(|error| {
            if error.status == StatusCode::NOT_FOUND {
                Refused::Membership
            } else {
                Refused::Socket
            }
        })?;
    crate::require_vault_write_tx(&mut tx, &room.user_id, &room.vault_id)
        .await
        .map_err(|error| {
            if error.status.is_client_error() {
                Refused::Starter
            } else {
                Refused::Socket
            }
        })?;
    tx.commit().await.map_err(|_| Refused::Socket)?;
    Ok(role != "viewer")
}

/// Session, membership and username of a person who is not necessarily
/// allowed to write, for the join routes.
async fn member(
    state: &AppState,
    headers: &HeaderMap,
    vault: &str,
) -> Result<(AuthUser, String, bool), ApiError> {
    enabled(state)?;
    let user = crate::current_user(state, headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    let (role, ..) = crate::require_vault_read_tx(&mut tx, &user.user_id, vault).await?;
    let username: String = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(&user.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok((user, username, role != "viewer"))
}
fn live_room(state: &AppState, vault: &str, id: &str) -> Result<Arc<Room>, ApiError> {
    state
        .cloud_ssh
        .rooms
        .lock()
        .map_err(ApiError::internal)?
        .get(id)
        .filter(|r| r.vault_id == vault && !*r.stop.borrow())
        .cloned()
        .ok_or_else(ApiError::not_found)
}

pub(crate) async fn joinable(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let (user, ..) = member(&state, &headers, &vault).await?;
    let mut sessions: Vec<Value> = state
        .cloud_ssh
        .rooms
        .lock()
        .map_err(ApiError::internal)?
        .values()
        .filter(|r| r.user_id != user.user_id && r.vault_id == vault && !*r.stop.borrow())
        .filter_map(|r| {
            let (columns, rows) = {
                let screen = r.screen.lock().unwrap();
                if !screen.running {
                    return None;
                }
                let (rows, columns) = screen.parser.screen().size();
                (columns, rows)
            };
            let mut collab = r.collab.lock().unwrap();
            collab.prune();
            (collab.starter_sockets > 0).then(|| {
                json!({"session_id": r.id, "host_id": r.host_id,
                    "starter_username": collab.starter_username, "created_at": r.created_at,
                    "columns": columns, "rows": rows,
                    "participants": collab.roster(&r.user_id).len()})
            })
        })
        .collect();
    sessions.sort_by(|a, b| a["created_at"].as_str().cmp(&b["created_at"].as_str()));
    Ok(Json(json!({"sessions": sessions})))
}

pub(crate) async fn request_join(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (user, username, _) = member(&state, &headers, &vault).await?;
    let room = live_room(&state, &vault, &id)?;
    if room.user_id == user.user_id || !room.screen.lock().unwrap().running {
        return Err(ApiError::not_found());
    }
    let mut collab = room.collab.lock().map_err(ApiError::internal)?;
    collab.prune();
    if collab.starter_sockets == 0 {
        return Err(ApiError::not_found());
    }
    let approved = collab.guests.contains_key(&user.user_id);
    let now = Instant::now();
    let previous = collab
        .requests
        .iter()
        .filter(|(_, r)| r.kind == Kind::Join && r.user_id == user.user_id && r.expires > now)
        .max_by_key(|(_, r)| r.serial)
        .map(|(id, r)| (id.clone(), r.decision, r.expires_at.clone()));
    match previous {
        Some((request_id, Decision::Pending, expires_at)) => {
            return Ok(Json(json!({"request_id": request_id, "expires_at": expires_at})));
        }
        // A refusal stands until that request would have expired anyway.
        Some((_, Decision::Denied, _)) => return Err(busy()),
        _ => {}
    }
    if !approved
        && collab
            .pending()
            .iter()
            .filter(|(_, r)| r.kind == Kind::Join)
            .count()
            >= MAX_PENDING_JOINS
    {
        return Err(busy());
    }
    collab
        .requests
        .retain(|_, r| !(r.kind == Kind::Join && r.user_id == user.user_id));
    let request_id = uuid::Uuid::new_v4().to_string();
    let expires_at = crate::cloud::epoch_rfc3339(crate::cloud::now_epoch() + REQUEST_SECONDS as i64);
    let serial = collab.next_serial();
    collab.requests.insert(
        request_id.clone(),
        Request {
            user_id: user.user_id,
            username,
            kind: Kind::Join,
            decision: if approved {
                Decision::Approved
            } else {
                Decision::Pending
            },
            serial,
            expires: now + Duration::from_secs(REQUEST_SECONDS),
            expires_at: expires_at.clone(),
        },
    );
    collab.touch();
    Ok(Json(
        json!({"request_id": request_id, "expires_at": expires_at}),
    ))
}

pub(crate) async fn join_status(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, id, request_id)): Path<(String, String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (user, ..) = member(&state, &headers, &vault).await?;
    let room = live_room(&state, &vault, &id)?;
    let mut collab = room.collab.lock().map_err(ApiError::internal)?;
    collab.prune();
    let request = collab
        .requests
        .get(&request_id)
        .filter(|r| r.kind == Kind::Join && r.user_id == user.user_id)
        .ok_or_else(ApiError::not_found)?;
    let status = match request.decision {
        Decision::Pending if request.expires > Instant::now() => "pending",
        Decision::Approved if collab.guests.contains_key(&user.user_id) => "approved",
        Decision::Denied => "denied",
        _ => "expired",
    };
    Ok(Json(json!({"status": status})))
}

/// Withdraws a pending request, or an approval that was never used. A refused
/// one stays, or withdrawing it would allow asking again at once.
pub(crate) async fn withdraw_join(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, id, request_id)): Path<(String, String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (user, ..) = member(&state, &headers, &vault).await?;
    let room = live_room(&state, &vault, &id)?;
    {
        let mut collab = room.collab.lock().map_err(ApiError::internal)?;
        if !collab
            .requests
            .get(&request_id)
            .is_some_and(|r| r.kind == Kind::Join && r.user_id == user.user_id)
        {
            return Err(ApiError::not_found());
        }
        if collab.requests[&request_id].decision != Decision::Denied {
            collab.requests.remove(&request_id);
        }
        if collab
            .guests
            .get(&user.user_id)
            .is_some_and(|g| g.sockets == 0 && !g.attached)
        {
            collab.guests.remove(&user.user_id);
        }
        collab.touch();
    }
    drop_tickets(&state, &room.id, &user.user_id);
    Ok(Json(json!({"withdrawn": true})))
}

/// The starter's answer. Both people are rechecked in one transaction before
/// anything changes.
async fn decide(
    state: &AppState,
    starter: &AuthUser,
    room: &Room,
    request_id: &str,
    allow: bool,
) -> Result<(), ApiError> {
    let found = {
        let mut collab = room.collab.lock().unwrap();
        collab.prune();
        collab
            .pending()
            .into_iter()
            .find(|(id, _)| id.as_str() == request_id)
            .map(|(_, r)| (r.user_id.clone(), r.username.clone(), r.kind))
    };
    // Answering a prompt that expired or was withdrawn changes nothing.
    let Some((user_id, username, kind)) = found else {
        return Ok(());
    };
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_collaboration_session_tx(
        &mut tx,
        &starter.session_id,
        &starter.user_id,
        &starter.device_id,
    )
    .await?;
    crate::require_vault_write_tx(&mut tx, &starter.user_id, &room.vault_id).await?;
    let access = crate::require_vault_read_tx(&mut tx, &user_id, &room.vault_id).await;
    tx.commit().await.map_err(ApiError::internal)?;
    let can_write = match access {
        Ok((role, ..)) => Some(role != "viewer"),
        Err(error) if error.status.is_client_error() => None,
        Err(error) => return Err(error),
    };
    let (action, moved) = {
        let mut collab = room.collab.lock().unwrap();
        if !collab
            .pending()
            .iter()
            .any(|(id, _)| id.as_str() == request_id)
        {
            return Ok(());
        }
        match (kind, can_write) {
            (_, None) => {
                collab.requests.remove(request_id);
                collab.touch();
                (None, None)
            }
            (Kind::Join, Some(can_write)) => {
                if let Some(request) = collab.requests.get_mut(request_id) {
                    request.decision = if allow {
                        Decision::Approved
                    } else {
                        Decision::Denied
                    };
                }
                if allow {
                    collab.add_guest(&user_id, &username, can_write);
                }
                collab.touch();
                let action = if allow {
                    "cloud_ssh.join_approved"
                } else {
                    "cloud_ssh.join_denied"
                };
                (Some(action), None)
            }
            (Kind::Control, Some(can_write)) => {
                collab.requests.remove(request_id);
                collab.touch();
                let present = collab.guests.get(&user_id).is_some_and(|g| g.sockets > 0);
                let moved = if allow && can_write && present {
                    collab.give_control(Some(user_id.clone()), &room.user_id)
                } else {
                    None
                };
                (None, moved)
            }
        }
    };
    if let Some(action) = action {
        note(state, room, action, Some(&starter.user_id), &user_id).await;
    }
    if let Some(target) = moved {
        note(
            state,
            room,
            "cloud_ssh.control_changed",
            Some(&starter.user_id),
            &target,
        )
        .await;
    }
    Ok(())
}

impl Room {
    fn description(&self) -> Value {
        let screen = self.screen.lock().unwrap();
        let (rows, columns) = screen.parser.screen().size();
        json!({"session_id": self.id, "host_id": self.host_id, "host_name": self.host_name,
            "window_name": self.window_name, "created_at": self.created_at,
            "columns": columns, "rows": rows, "state": if screen.running {"running"} else {"connecting"},
            "attached_devices": 8 - self.attachments.available_permits()})
    }
    fn snapshot(&self) -> (Value, broadcast::Receiver<Arc<str>>) {
        // Subscribe under the same lock used to publish output, so a snapshot
        // and the following sequence have neither a gap nor duplicated bytes.
        let screen = self.screen.lock().unwrap();
        let receiver = self.events.subscribe();
        let (rows, columns) = screen.parser.screen().size();
        (
            json!({"type":"snapshot", "sequence":screen.sequence, "columns":columns, "rows":rows,
            "data": STANDARD.encode(screen.snapshot_bytes())}),
            receiver,
        )
    }
    fn publish(&self, data: &[u8]) {
        let mut screen = self.screen.lock().unwrap();
        screen.pending.process(data);
        screen.parser.process(data);
        screen.sequence += 1;
        let _ = self.events.send(
            json!({"type":"output", "sequence":screen.sequence, "data":STANDARD.encode(data)})
                .to_string()
                .into(),
        );
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct ProbeRequest {
    target_host: String,
    target_port: u16,
}
struct HostKeyHandler {
    expected: Option<String>,
    observed: Arc<Mutex<Option<(String, String)>>>,
}
impl client::Handler for HostKeyHandler {
    type Error = russh::Error;
    async fn check_server_key(
        &mut self,
        key: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let public = key.public_key();
        let fingerprint = public.fingerprint(russh::keys::HashAlg::Sha256).to_string();
        *self.observed.lock().unwrap() =
            Some((public.algorithm().to_string(), fingerprint.clone()));
        Ok(self.expected.as_deref() == Some(&fingerprint))
    }
}
fn ssh_config() -> Arc<client::Config> {
    Arc::new(client::Config {
        inactivity_timeout: None,
        keepalive_interval: Some(Duration::from_secs(30)),
        keepalive_max: 3,
        ..Default::default()
    })
}
pub(crate) async fn probe(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
    Json(req): Json<ProbeRequest>,
) -> Result<Json<Value>, ApiError> {
    authorize(&state, &headers, &vault).await?;
    let _permit = state
        .cloud_ssh
        .slots
        .clone()
        .try_acquire_owned()
        .map_err(|_| busy())?;
    let ip = crate::relay::resolve_cloud_ssh_target(&req.target_host, req.target_port).await?;
    let observed = Arc::new(Mutex::new(None));
    // Refuse the handshake before user authentication. No credentials are sent.
    let _ = timeout(
        IO_TIMEOUT,
        client::connect(
            ssh_config(),
            SocketAddr::new(ip, req.target_port),
            HostKeyHandler {
                expected: None,
                observed: observed.clone(),
            },
        ),
    )
    .await;
    let (algorithm, fingerprint) = observed.lock().unwrap().clone().ok_or_else(ssh_error)?;
    Ok(Json(
        json!({"algorithm":algorithm, "fingerprint":fingerprint}),
    ))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct StartRequest {
    session_id: String,
    host_id: String,
    host_name: String,
    window_name: String,
    target_host: String,
    target_port: u16,
    username: String,
    fingerprint: String,
    #[serde(default)]
    password: Option<String>,
    #[serde(default)]
    private_key: Option<String>,
    #[serde(default)]
    passphrase: Option<String>,
    columns: u16,
    rows: u16,
}
impl Drop for StartRequest {
    fn drop(&mut self) {
        self.password.zeroize();
        self.private_key.zeroize();
        self.passphrase.zeroize();
    }
}
fn valid_size(columns: u16, rows: u16) -> bool {
    (1..=300).contains(&columns) && (1..=200).contains(&rows)
}
pub(crate) async fn start(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
    Json(req): Json<StartRequest>,
) -> Result<Json<Value>, ApiError> {
    let user = authorize(&state, &headers, &vault).await?;
    if !crate::is_canonical_uuid(&req.session_id)
        || !crate::is_canonical_uuid(&req.host_id)
        || req.host_name.len() > 256
        || req.window_name.len() > 128
        || req.username.is_empty()
        || req.username.len() > 256
        || !valid_size(req.columns, req.rows)
        || req.fingerprint.len() != 50
        || req
            .private_key
            .as_ref()
            .is_some_and(|k| k.len() > 128 * 1024)
        || req.password.as_ref().is_some_and(|p| p.len() > 16 * 1024)
    {
        return Err(ApiError::bad_request(
            "CLOUD_SSH_INVALID",
            "invalid cloud SSH request",
        ));
    }
    let permit = state
        .cloud_ssh
        .slots
        .clone()
        .try_acquire_owned()
        .map_err(|_| busy())?;
    let ip = crate::relay::resolve_cloud_ssh_target(&req.target_host, req.target_port).await?;
    let (commands, command_rx) = mpsc::channel(64);
    let (stop, stop_rx) = watch::channel(false);
    let room = Arc::new(Room {
        id: req.session_id.clone(),
        user_id: user.user_id.clone(),
        vault_id: vault.clone(),
        host_id: req.host_id.clone(),
        host_name: req.host_name.clone(),
        window_name: req.window_name.clone(),
        created_at: crate::now_rfc3339(),
        screen: Mutex::new(Screen {
            parser: vt100::Parser::new(req.rows, req.columns, 1000),
            pending: PendingSequence::default(),
            running: false,
            sequence: 0,
        }),
        events: broadcast::channel(256).0,
        commands,
        stop,
        attachments: Arc::new(Semaphore::new(8)),
        peers: Mutex::new(Vec::new()),
        collab: Default::default(),
    });
    // Recheck the initiating login and host under the Vault writer fence.
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_authenticated_vault_write_tx(&mut tx, &user, &vault).await?;
    let exists: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM record_heads WHERE vault_id=? AND record_id=? AND deleted=0)",
    )
    .bind(&vault)
    .bind(&req.host_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if !exists {
        return Err(ApiError::not_found());
    }
    tx.commit().await.map_err(ApiError::internal)?;
    {
        let mut rooms = state.cloud_ssh.rooms.lock().map_err(ApiError::internal)?;
        if rooms.contains_key(&req.session_id) {
            return Err(ApiError::conflict(
                "CLOUD_SSH_EXISTS",
                "cloud SSH window already exists",
            ));
        }
        if rooms.values().filter(|r| r.user_id == user.user_id).count() >= MAX_PER_USER {
            return Err(busy());
        }
        rooms.insert(room.id.clone(), room.clone());
    }
    // The actor owns startup as well as the PTY, even if the HTTP request is
    // cancelled after creating it. Its permit/registry entry always get freed.
    let (ready_tx, ready_rx) = tokio::sync::oneshot::channel();
    let room_task = room.clone();
    tokio::spawn(async move {
        let _permit = permit;
        let opened = timeout(Duration::from_secs(25), open_ssh(&req, ip)).await;
        drop(req);
        match opened {
            Ok(Ok((ssh, channel))) => {
                room_task.screen.lock().unwrap().running = true;
                let _ = ready_tx.send(Ok(()));
                run_ssh(&state, &room_task, ssh, channel, command_rx, stop_rx).await;
            }
            _ => {
                let _ = ready_tx.send(Err(ssh_error()));
            }
        }
        room_task.screen.lock().unwrap().running = false;
        let _ = room_task.events.send(Arc::from(SESSION_ENDED_FRAME));
        let mut rooms = state.cloud_ssh.rooms.lock().unwrap();
        if rooms
            .get(&room_task.id)
            .is_some_and(|r| Arc::ptr_eq(r, &room_task))
        {
            rooms.remove(&room_task.id);
        }
        drop(rooms);
        state
            .cloud_ssh
            .tickets
            .lock()
            .unwrap()
            .retain(|_, t| t.room.id != room_task.id);
    });
    ready_rx.await.map_err(|_| ssh_error())??;
    Ok(Json(room.description()))
}
async fn open_ssh(
    req: &StartRequest,
    ip: std::net::IpAddr,
) -> Result<(client::Handle<HostKeyHandler>, russh::Channel<client::Msg>), ApiError> {
    let mut ssh = client::connect(
        ssh_config(),
        SocketAddr::new(ip, req.target_port),
        HostKeyHandler {
            expected: Some(req.fingerprint.clone()),
            observed: Default::default(),
        },
    )
    .await
    .map_err(|_| ssh_error())?;
    let authenticated = if let Some(key) = &req.private_key {
        let key = russh::keys::decode_secret_key(key, req.passphrase.as_deref())
            .map_err(|_| ssh_error())?;
        let hash = ssh
            .best_supported_rsa_hash()
            .await
            .map_err(|_| ssh_error())?
            .flatten();
        ssh.authenticate_publickey(
            &req.username,
            PrivateKeyWithHashAlg::new(Arc::new(key), hash),
        )
        .await
    } else if let Some(password) = &req.password {
        ssh.authenticate_password(&req.username, password).await
    } else {
        return Err(ssh_error());
    }
    .map_err(|_| ssh_error())?;
    if !authenticated.success() {
        return Err(ssh_error());
    }
    let mut channel = ssh.channel_open_session().await.map_err(|_| ssh_error())?;
    channel
        .request_pty(
            true,
            "xterm-256color",
            req.columns as u32,
            req.rows as u32,
            0,
            0,
            &[],
        )
        .await
        .map_err(|_| ssh_error())?;
    expect_success(&mut channel).await?;
    channel.request_shell(true).await.map_err(|_| ssh_error())?;
    expect_success(&mut channel).await?;
    Ok((ssh, channel))
}
async fn expect_success(channel: &mut russh::Channel<client::Msg>) -> Result<(), ApiError> {
    loop {
        match channel.wait().await {
            Some(ChannelMsg::Success) => return Ok(()),
            // OpenSSH can adjust its channel window before acknowledging a
            // PTY/shell request. These notifications are not request replies.
            Some(ChannelMsg::WindowAdjusted { .. } | ChannelMsg::XonXoff { .. }) => {}
            _ => return Err(ssh_error()),
        }
    }
}
async fn run_ssh(
    state: &AppState,
    room: &Room,
    ssh: client::Handle<HostKeyHandler>,
    channel: russh::Channel<client::Msg>,
    mut commands: mpsc::Receiver<Command>,
    mut stop: watch::Receiver<bool>,
) {
    let (mut read, write) = channel.split();
    let mut check = tokio::time::interval(Duration::from_secs(2));
    loop {
        if *stop.borrow() {
            break;
        }
        tokio::select! {
            _ = stop.changed() => break,
            _ = check.tick() => {
                // The account owns the cloud job, so revoking the device which
                // started it only disconnects that device's attachments.
                if crate::require_vault(state, &room.user_id, &room.vault_id, true).await.is_err() { break; }
                sweep(state, room).await;
            }
            msg = read.wait() => match msg {
                Some(ChannelMsg::Data { data }) | Some(ChannelMsg::ExtendedData { data, .. }) => room.publish(&data),
                None | Some(ChannelMsg::Close) => break,
                _ => {}
            },
            command = commands.recv() => match command {
                Some(Command::Input(bytes)) => {
                    if !matches!(timeout(IO_TIMEOUT, write.data_bytes(bytes)).await, Ok(Ok(()))) { break; }
                }
                Some(Command::Resize(columns, rows)) => {
                    if !matches!(timeout(IO_TIMEOUT, write.window_change(columns as u32, rows as u32, 0, 0)).await, Ok(Ok(()))) { break; }
                    let mut screen = room.screen.lock().unwrap();
                    screen.parser.screen_mut().set_size(rows, columns);
                    screen.sequence += 1;
                    let _ = room.events.send(json!({"type":"resize", "sequence":screen.sequence, "columns":columns, "rows":rows}).to_string().into());
                }
                None => break,
            }
        }
    }
    // Explicit stop (or remote EOF) closes the PTY and all its attachments.
    let _ = timeout(IO_TIMEOUT, write.close()).await;
    let _ = timeout(
        IO_TIMEOUT,
        ssh.disconnect(russh::Disconnect::ByApplication, "", "en"),
    )
    .await;
}
pub(crate) async fn list(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let user = authorize(&state, &headers, &vault).await?;
    let mut rooms: Vec<_> = state
        .cloud_ssh
        .rooms
        .lock()
        .map_err(ApiError::internal)?
        .values()
        .filter(|r| r.user_id == user.user_id && r.vault_id == vault && !*r.stop.borrow())
        .map(|r| r.description())
        .collect();
    rooms.sort_by(|a, b| a["created_at"].as_str().cmp(&b["created_at"].as_str()));
    Ok(Json(json!({"sessions": rooms})))
}
pub(crate) async fn stop(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    let user = authorize(&state, &headers, &vault).await?;
    revalidate(&state, &user, &vault).await?;
    let room = owned_room(&state, &user, &vault, &id)?;
    room.stop.send_replace(true);
    state
        .cloud_ssh
        .tickets
        .lock()
        .unwrap()
        .retain(|_, t| t.room.id != id);
    Ok(Json(json!({"ended":true})))
}
pub(crate) async fn ticket(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault, id)): Path<(String, String)>,
    body: Bytes,
) -> Result<Json<Value>, ApiError> {
    enabled(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    // Older clients send `{}` or nothing; only an explicit 1 opts in.
    let requested = serde_json::from_slice::<Value>(&body)
        .ok()
        .and_then(|body| body.get("collaboration").cloned());
    if requested.as_ref().is_some_and(|v| v.as_u64() != Some(1)) {
        return Err(ApiError::bad_request(
            "CLOUD_SSH_INVALID",
            "invalid cloud SSH request",
        ));
    }
    let room = live_room(&state, &vault, &id);
    let guest = room.as_ref().is_ok_and(|r| r.user_id != user.user_id);
    crate::require_vault(&state, &user.user_id, &vault, !guest && room.is_ok()).await?;
    let room = room?;
    if guest {
        let mut collab = room.collab.lock().map_err(ApiError::internal)?;
        collab.prune();
        if !collab.guests.contains_key(&user.user_id) {
            return Err(ApiError::not_found());
        }
    }
    // A guest's socket is always a collaboration socket.
    let collaboration = guest || requested.is_some();
    let mut bytes = [0u8; 32];
    rand::rngs::OsRng.fill_bytes(&mut bytes);
    let token = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes);
    let mut tickets = state.cloud_ssh.tickets.lock().map_err(ApiError::internal)?;
    tickets.retain(|_, t| t.expires > Instant::now());
    if tickets.len() >= 4096
        || tickets
            .values()
            .filter(|t| t.user.user_id == user.user_id)
            .count()
            >= 16
    {
        return Err(busy());
    }
    tickets.insert(
        crate::sha256_hex(token.as_bytes()),
        Ticket {
            user,
            room,
            collaboration,
            expires: Instant::now() + Duration::from_secs(30),
        },
    );
    Ok(Json(json!({"ticket": token})))
}
pub(crate) async fn connect(
    State(state): State<AppState>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Result<impl IntoResponse, ApiError> {
    enabled(&state)?;
    // Native clients may omit Origin; browsers must match the configured
    // public origin exactly, including rejecting duplicate Origin headers.
    let mut origins = headers.get_all(ORIGIN).iter();
    if let Some(origin) = origins.next() {
        if origins.next().is_some() || origin.to_str().ok() != state.config.public_origin.as_deref()
        {
            return Err(ApiError::forbidden(
                "ORIGIN_DENIED",
                "websocket origin is not allowed",
            ));
        }
    }
    let permit = state
        .cloud_ssh
        .sockets
        .clone()
        .try_acquire_owned()
        .map_err(|_| busy())?;
    Ok(ws
        .max_message_size(32 * 1024)
        .max_frame_size(32 * 1024)
        .on_upgrade(move |socket| async move {
            let _permit = permit;
            let _ = serve_socket(socket, state).await;
        }))
}
async fn send(socket: &mut WebSocket, value: impl Into<String>) -> Result<(), ()> {
    timeout(IO_TIMEOUT, socket.send(Message::Text(value.into().into())))
        .await
        .map_err(|_| ())?
        .map_err(|_| ())
}
#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
enum InputFrame {
    Input {
        data: String,
        #[serde(default)]
        automatic: bool,
    },
    Resize {
        columns: u16,
        rows: u16,
    },
    // Accepted from collaboration sockets only.
    Decide {
        request_id: String,
        allow: bool,
    },
    TakeControl,
    Remove {
        user_id: String,
    },
    RequestControl,
    ReleaseControl,
}
/// What one attachment is: a device of the starter, or an approved guest.
struct Attached {
    user: AuthUser,
    room: Arc<Room>,
    /// The approval this guest socket was admitted under.
    guest: Option<u64>,
    collaboration: bool,
    peer_id: String,
}
impl Attached {
    fn admitted(&self) -> bool {
        self.guest.is_none_or(|serial| {
            self.room
                .collab
                .lock()
                .unwrap()
                .guests
                .get(&self.user.user_id)
                .is_some_and(|g| g.serial == serial)
        })
    }
}
/// Gives back the attachment's place however the socket task ends.
struct PeerGuard {
    room: Arc<Room>,
    peer_id: String,
    user_id: String,
    guest: Option<u64>,
    collaboration: bool,
}
impl Drop for PeerGuard {
    fn drop(&mut self) {
        self.room
            .peers
            .lock()
            .unwrap()
            .retain(|id| id != &self.peer_id);
        let mut collab = self.room.collab.lock().unwrap();
        match self.guest {
            Some(serial) => {
                if let Some(guest) = collab.guests.get_mut(&self.user_id)
                    && guest.serial == serial
                {
                    guest.sockets = guest.sockets.saturating_sub(1);
                    guest.idle_since = Instant::now();
                    collab.touch();
                }
            }
            None if self.collaboration => {
                collab.starter_sockets = collab.starter_sockets.saturating_sub(1);
                collab.touch();
            }
            None => {}
        }
    }
}

async fn serve_socket(mut socket: WebSocket, state: AppState) -> Result<(), ()> {
    let token = match timeout(Duration::from_secs(5), socket.recv()).await {
        Ok(Some(Ok(Message::Text(token)))) if crate::relay::is_valid_ticket(&token) => token,
        _ => return Err(()),
    };
    let ticket = state
        .cloud_ssh
        .tickets
        .lock()
        .map_err(|_| ())?
        .remove(&crate::sha256_hex(token.as_bytes()))
        .ok_or(())?;
    if ticket.expires <= Instant::now() {
        return Err(());
    }
    let Ticket {
        user,
        room,
        collaboration,
        ..
    } = ticket;
    let peer_id = uuid::Uuid::new_v4().to_string();
    let mut _attachment = None;
    let guest = if user.user_id == room.user_id {
        revalidate(&state, &user, &room.vault_id)
            .await
            .map_err(|_| ())?;
        owned_room(&state, &user, &room.vault_id, &room.id).map_err(|_| ())?;
        _attachment = Some(
            room.attachments
                .clone()
                .try_acquire_owned()
                .map_err(|_| ())?,
        );
        let username: Option<String> = if collaboration {
            sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
                .bind(&user.user_id)
                .fetch_optional(&state.db)
                .await
                .map_err(|_| ())?
        } else {
            None
        };
        room.peers.lock().unwrap().push(peer_id.clone());
        if collaboration {
            let mut collab = room.collab.lock().unwrap();
            collab.starter_username = username.unwrap_or_default();
            collab.starter_sockets += 1;
            collab.touch();
        }
        None
    } else {
        let can_write = check_guest(&state, &user, &room).await.map_err(|_| ())?;
        live_room(&state, &room.vault_id, &room.id).map_err(|_| ())?;
        let mut collab = room.collab.lock().unwrap();
        collab.prune();
        let total: usize = collab.guests.values().map(|g| g.sockets).sum();
        let approved = collab.guests.get_mut(&user.user_id).ok_or(())?;
        if total >= MAX_GUEST_SOCKETS || approved.sockets >= MAX_SOCKETS_PER_GUEST {
            return Err(());
        }
        approved.sockets += 1;
        approved.attached = true;
        approved.can_write = can_write;
        let serial = approved.serial;
        collab.touch();
        Some(serial)
    };
    let guard = PeerGuard {
        room: room.clone(),
        peer_id: peer_id.clone(),
        user_id: user.user_id.clone(),
        guest,
        collaboration,
    };
    let attached = Attached {
        user,
        room,
        guest,
        collaboration,
        peer_id,
    };
    let result = serve_attached(&mut socket, &state, &attached).await;
    drop(guard);
    if attached.guest.is_some() {
        guest_detached(&state, &attached).await;
    }
    result
}

/// A guest's last socket closing: they left, and control returns to the starter.
/// A removed guest is already gone and was audited as removed.
async fn guest_detached(state: &AppState, attached: &Attached) {
    let room = &attached.room;
    let user_id = &attached.user.user_id;
    let held_control = {
        let collab = room.collab.lock().unwrap();
        if !collab
            .guests
            .get(user_id)
            .is_some_and(|g| Some(g.serial) == attached.guest && g.sockets == 0)
        {
            return;
        }
        collab.controller.as_deref() == Some(user_id)
    };
    note(state, room, "cloud_ssh.left", Some(user_id), user_id).await;
    if held_control {
        give_control(state, room, None, Some(user_id)).await;
    }
}

async fn serve_attached(
    socket: &mut WebSocket,
    state: &AppState,
    attached: &Attached,
) -> Result<(), ()> {
    let room = &attached.room;
    let mut stop = room.stop.subscribe();
    let (mut roster, frame) = {
        let collab = room.collab.lock().unwrap();
        (
            collab.changed.subscribe(),
            collab.frame(&room.user_id, &attached.user.user_id),
        )
    };
    let (snapshot, mut events) = room.snapshot();
    send(socket, snapshot.to_string()).await?;
    if attached.collaboration {
        send(socket, frame.clone()).await?;
    }
    let mut last_frame = frame;
    let mut check = tokio::time::interval(Duration::from_secs(2));
    let mut last_seen = Instant::now();
    loop {
        if *stop.borrow() {
            return send(socket, SESSION_ENDED_FRAME.to_owned()).await;
        }
        tokio::select! {
            _ = stop.changed() => return send(socket, SESSION_ENDED_FRAME.to_owned()).await,
            _ = roster.changed(), if attached.collaboration => {
                roster.mark_unchanged();
                if !attached.admitted() { return send(socket, REMOVED_FRAME.to_owned()).await; }
                let frame = room.collab.lock().unwrap().frame(&room.user_id, &attached.user.user_id);
                if frame != last_frame {
                    send(socket, frame.clone()).await?;
                    last_frame = frame;
                }
            },
            event = events.recv() => match event {
                Ok(event) => {
                    if !attached.admitted() { return send(socket, REMOVED_FRAME.to_owned()).await; }
                    send(socket, event.to_string()).await?;
                    if &*event == SESSION_ENDED_FRAME { return Ok(()); }
                },
                // Slow consumers reconnect to an atomic screen snapshot.
                Err(_) => return Err(()),
            },
            _ = check.tick() => {
                if last_seen.elapsed() > Duration::from_secs(15) { return Err(()); }
                if attached.guest.is_some() {
                    if !recheck_guest(socket, state, attached).await? { return Ok(()); }
                } else {
                    revalidate(state, &attached.user, &room.vault_id).await.map_err(|_| ())?;
                    if attached.collaboration { sweep(state, room).await; }
                }
                // Expiry alone changes the list without anybody acting.
                if attached.collaboration {
                    let frame = room.collab.lock().unwrap().frame(&room.user_id, &attached.user.user_id);
                    if frame != last_frame {
                        if !attached.admitted() { return send(socket, REMOVED_FRAME.to_owned()).await; }
                        send(socket, frame.clone()).await?;
                        last_frame = frame;
                    }
                }
                timeout(IO_TIMEOUT, socket.send(Message::Ping(Vec::new().into()))).await.map_err(|_| ())?.map_err(|_| ())?;
            },
            message = socket.recv() => match message {
                Some(Ok(Message::Text(text))) => {
                    last_seen = Instant::now();
                    let frame = serde_json::from_str::<InputFrame>(&text).map_err(|_| ())?;
                    if attached.guest.is_some() {
                        if !guest_frame(socket, state, attached, frame).await? { return Ok(()); }
                    } else {
                        starter_frame(state, attached, frame).await?;
                    }
                },
                Some(Ok(Message::Ping(bytes))) => { socket.send(Message::Pong(bytes)).await.map_err(|_| ())?; },
                Some(Ok(Message::Pong(_))) => { last_seen = Instant::now(); },
                _ => return Ok(()),
            }
        }
    }
}

/// `Ok(false)` means the guest was told why and the socket is done.
async fn recheck_guest(
    socket: &mut WebSocket,
    state: &AppState,
    attached: &Attached,
) -> Result<bool, ()> {
    let room = &attached.room;
    if !attached.admitted() {
        send(socket, REMOVED_FRAME.to_owned()).await?;
        return Ok(false);
    }
    match check_guest(state, &attached.user, room).await {
        Ok(can_write) => {
            set_guest_write(state, room, &attached.user.user_id, can_write).await;
            Ok(true)
        }
        Err(Refused::Membership) => {
            remove_guest(state, room, &attached.user.user_id, None).await;
            send(socket, REMOVED_FRAME.to_owned()).await?;
            Ok(false)
        }
        Err(Refused::Starter) => {
            room.stop.send_replace(true);
            send(socket, SESSION_ENDED_FRAME.to_owned()).await?;
            Ok(false)
        }
        Err(Refused::Socket) => Err(()),
    }
}

fn input_bytes(data: &str) -> Result<Vec<u8>, ()> {
    let bytes = STANDARD.decode(data).map_err(|_| ())?;
    if bytes.is_empty() || bytes.len() > MAX_INPUT {
        return Err(());
    }
    Ok(bytes)
}

async fn starter_frame(state: &AppState, attached: &Attached, frame: InputFrame) -> Result<(), ()> {
    let room = &attached.room;
    let user = &attached.user;
    revalidate(state, user, &room.vault_id)
        .await
        .map_err(|_| ())?;
    let command = match frame {
        InputFrame::Input { data, automatic } => {
            // Only one emulator of the starter answers terminal queries. Human
            // keystrokes still work from every attachment.
            if automatic && room.peers.lock().unwrap().first() != Some(&attached.peer_id) {
                return Ok(());
            }
            let bytes = input_bytes(&data)?;
            // Typing takes control back at once; an emulator reply does not.
            if !automatic {
                give_control(state, room, None, Some(&user.user_id)).await;
            }
            Command::Input(bytes)
        }
        InputFrame::Resize { columns, rows } if valid_size(columns, rows) => {
            // The picture follows whoever is typing.
            if room.collab.lock().unwrap().controller.is_some() {
                return Ok(());
            }
            Command::Resize(columns, rows)
        }
        InputFrame::Resize { .. } => return Err(()),
        _ if !attached.collaboration => return Err(()),
        InputFrame::Decide { request_id, allow } => {
            return decide(state, user, room, &request_id, allow)
                .await
                .map_err(|_| ());
        }
        InputFrame::TakeControl => {
            give_control(state, room, None, Some(&user.user_id)).await;
            return Ok(());
        }
        InputFrame::Remove { user_id } => {
            remove_guest(state, room, &user_id, Some(&user.user_id)).await;
            return Ok(());
        }
        InputFrame::RequestControl | InputFrame::ReleaseControl => return Ok(()),
    };
    room.commands.try_send(command).map_err(|_| ())
}

/// Frames a guest is not entitled to are dropped, never acted on.
/// `Ok(false)` closes the socket.
async fn guest_frame(
    socket: &mut WebSocket,
    state: &AppState,
    attached: &Attached,
    frame: InputFrame,
) -> Result<bool, ()> {
    let room = &attached.room;
    let user_id = &attached.user.user_id;
    let command = match frame {
        InputFrame::Input { data, automatic } => {
            let bytes = input_bytes(&data)?;
            if automatic {
                return Ok(true);
            }
            Command::Input(bytes)
        }
        InputFrame::Resize { columns, rows } if valid_size(columns, rows) => {
            Command::Resize(columns, rows)
        }
        InputFrame::Resize { .. } => return Err(()),
        InputFrame::RequestControl => {
            if !recheck_guest(socket, state, attached).await? {
                return Ok(false);
            }
            let mut collab = room.collab.lock().unwrap();
            collab.prune();
            let Some((username, can_write)) = collab
                .guests
                .get(user_id)
                .map(|g| (g.username.clone(), g.can_write))
            else {
                return Ok(true);
            };
            let asked = collab
                .pending()
                .iter()
                .any(|(_, r)| r.kind == Kind::Control && &r.user_id == user_id);
            if can_write && !asked && collab.controller.as_deref() != Some(user_id) {
                let serial = collab.next_serial();
                collab.requests.insert(
                    uuid::Uuid::new_v4().to_string(),
                    Request {
                        user_id: user_id.clone(),
                        username,
                        kind: Kind::Control,
                        decision: Decision::Pending,
                        serial,
                        expires: Instant::now() + Duration::from_secs(REQUEST_SECONDS),
                        expires_at: String::new(),
                    },
                );
                collab.touch();
            }
            return Ok(true);
        }
        InputFrame::ReleaseControl => {
            let held = {
                let mut collab = room.collab.lock().unwrap();
                collab
                    .requests
                    .retain(|_, r| !(r.kind == Kind::Control && &r.user_id == user_id));
                collab.touch();
                collab.controller.as_deref() == Some(user_id)
            };
            if held {
                give_control(state, room, None, Some(user_id)).await;
            }
            return Ok(true);
        }
        InputFrame::Decide { .. } | InputFrame::TakeControl | InputFrame::Remove { .. } => {
            return Ok(true);
        }
    };
    let controls = |collab: &Collab| collab.controller.as_deref() == Some(user_id);
    if !controls(&room.collab.lock().unwrap()) {
        return Ok(true);
    }
    // Right before typing: membership, write role and the starter's own right.
    if !recheck_guest(socket, state, attached).await? {
        return Ok(false);
    }
    // Checked and queued under one lock, so control cannot move in between.
    let collab = room.collab.lock().unwrap();
    if controls(&collab) && attached.guest == collab.guests.get(user_id).map(|g| g.serial) {
        if room.commands.capacity() <= RESERVED_COMMANDS {
            return Err(());
        }
        room.commands.try_send(command).map_err(|_| ())?;
    }
    Ok(true)
}

#[cfg(test)]
#[path = "cloud_ssh_tests.rs"]
mod tests;
