//! Asking to join a colleague's directly connected terminal (protocol v3).
//!
//! An offer says which direct sessions of a member can be joined. Offers, join
//! requests, approvals and control requests live in memory only, beside the
//! rooms and under the same lock. Lock order as for the rooms: SQLite writer
//! transaction first, the registry lock afterwards, never across an await.

use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};

use axum::{
    Json,
    extract::{FromRequest, Path, Request, State},
    http::{HeaderMap, StatusCode},
};
use chrono::{DateTime, SecondsFormat, Utc};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Sqlite, Transaction};
use tokio::sync::broadcast;
use uuid::Uuid;

use super::*;
use crate::cloud;

const OFFER_SECONDS: u64 = 90;
/// How long a join or control request waits for the person whose terminal it is.
const REQUEST_SECONDS: u64 = 60;
const MAX_PENDING_JOINS: usize = 8;
const MAX_SESSIONS: usize = 64;
const MAX_WINDOWS_PER_USER_VAULT: usize = 16;
const MAX_OFFERS: usize = 4096;
const MAX_ROOMS_PER_USER: usize = 16;
const UNUSED_APPROVAL: Duration = Duration::from_secs(60);
const RECONNECT_GRACE: Duration = Duration::from_secs(10 * 60);
pub(super) const SESSION_SECONDS: i64 = 12 * 60 * 60;
pub(super) const BYTES_WINDOW_SECONDS: i64 = 60 * 60;

pub(super) struct Offer {
    vault_id: String,
    user_id: String,
    device_id: String,
    auth_session_id: String,
    client_id: String,
    username: String,
    host_id: String,
    started_at: String,
    columns: u16,
    rows: u16,
    pub(super) expires: Instant,
    pub(super) requests: HashMap<String, JoinRequest>,
}

impl Offer {
    pub(super) fn belongs_to(&self, vault_id: &str, user: &AuthUser) -> bool {
        self.vault_id == vault_id
            && self.user_id == user.user_id
            && self.device_id == user.device_id
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub(super) enum Decision {
    Pending,
    Approved,
    Denied,
}

pub(super) struct JoinRequest {
    user_id: String,
    device_id: String,
    auth_session_id: String,
    username: String,
    device_name: String,
    decision: Decision,
    serial: u64,
    pub(super) expires: Instant,
    expires_at: String,
}

/// What a v3 room keeps beyond a v1/v2 room.
pub(super) struct SharedRoom {
    pub(super) expires_at: String,
    host_username: String,
    serial: u64,
    host_attached: bool,
    pub(super) guests: HashMap<Target, Guest>,
    pub(super) control_requests: HashMap<String, ControlRequest>,
    pub(super) bytes_window_started: i64,
    last_roster: String,
}

/// An approved device. A revoked one keeps its keybox so that frames the host
/// still sends to it are dropped rather than ending the room.
pub(super) struct Guest {
    username: String,
    can_write: bool,
    serial: u64,
    pub(super) attached: bool,
    pub(super) idle_since: Option<Instant>,
    pub(super) revoked: bool,
}

pub(super) struct ControlRequest {
    target: Target,
    pub(super) expires: Instant,
}

/// Vault audit line waiting to be written outside the registry lock.
pub(super) struct Note {
    vault_id: String,
    session_id: String,
    action: &'static str,
    pub(super) actor: Option<String>,
    target: String,
}

/// Login sessions whose offers have news; the notification socket listens.
pub(super) struct Wake(broadcast::Sender<String>);

impl Default for Wake {
    fn default() -> Self {
        Self(broadcast::channel(256).0)
    }
}

/// The person approved by an answer to a join request.
struct Approval {
    request_id: String,
    username: String,
    can_write: bool,
}

/// Same code, status and text as the server-hosted join routes.
fn busy() -> ApiError {
    ApiError::new(
        StatusCode::TOO_MANY_REQUESTS,
        "CLOUD_SSH_BUSY",
        "cloud SSH capacity is full",
    )
}

fn request_unavailable() -> ApiError {
    ApiError::conflict(
        "TERMINAL_JOIN_REQUEST_UNAVAILABLE",
        "there is no pending join request for this device",
    )
}

fn invalid() -> ApiError {
    ApiError::invalid_envelope("terminal join request is invalid")
}

fn in_seconds(seconds: u64) -> String {
    (Utc::now() + chrono::Duration::seconds(seconds as i64))
        .to_rfc3339_opts(SecondsFormat::Secs, true)
}

impl CollaborationState {
    pub(crate) fn subscribe_wake(&self) -> broadcast::Receiver<String> {
        self.inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .wake
            .0
            .subscribe()
    }

    /// Whether this login session offers anything right now.
    pub(crate) fn has_offer(&self, auth_session_id: &str) -> bool {
        self.inner.lock().is_ok_and(|registry| {
            registry
                .offers
                .values()
                .any(|o| o.auth_session_id == auth_session_id && o.expires > Instant::now())
        })
    }
}

/// Writes the audit lines collected under the lock. Vault scope, people and
/// times only.
pub(super) async fn flush_notes(state: &AppState) {
    let notes = match state.collaboration.inner.lock() {
        Ok(mut registry) => std::mem::take(&mut registry.notes),
        Err(_) => return,
    };
    for note in notes {
        let mut entry = cloud::AuditEntry::vault(&note.vault_id, note.action)
            .connection(&note.session_id)
            .detail(format!("user_id={}", note.target));
        if let Some(actor) = note.actor.as_deref() {
            entry = entry.actor(actor);
        }
        cloud::audit(state, entry, cloud::now_epoch()).await;
    }
}

fn note(
    registry: &mut Registry,
    session_id: &str,
    action: &'static str,
    actor: Option<&str>,
    target: &str,
) {
    let Some(vault_id) = registry.rooms.get(session_id).map(|r| r.vault_id.clone()) else {
        return;
    };
    registry.notes.push(Note {
        vault_id,
        session_id: session_id.to_owned(),
        action,
        actor: actor.map(str::to_owned),
        target: target.to_owned(),
    });
}

fn prune_offers(registry: &mut Registry) {
    let now = Instant::now();
    registry.offers.retain(|_, offer| {
        // A join record stays another minute, so its requester can still read
        // the answer (or that none came).
        offer
            .requests
            .retain(|_, r| r.expires + Duration::from_secs(REQUEST_SECONDS) > now);
        offer.expires > now
    });
}

/// Ends approvals nobody used, or whose device stayed away too long.
pub(super) fn prune_guests(registry: &mut Registry, session_id: &str) {
    let now = Instant::now();
    let Some(shared) = registry.shared.get_mut(session_id) else {
        return;
    };
    let mut lapsed = Vec::new();
    for (target, guest) in &mut shared.guests {
        let grace = if guest.attached {
            RECONNECT_GRACE
        } else {
            UNUSED_APPROVAL
        };
        if !guest.revoked && guest.idle_since.is_some_and(|since| since + grace <= now) {
            guest.revoked = true;
            lapsed.push(target.clone());
        }
    }
    for target in lapsed {
        drop_target(registry, session_id, &target);
    }
}

fn drop_target(registry: &mut Registry, session_id: &str, target: &Target) {
    registry.tickets.retain(|_, ticket| {
        ticket.session_id != session_id
            || ticket.user_id != target.user_id
            || ticket.device_id != target.device_id
    });
    if let Some(room) = registry.rooms.get_mut(session_id)
        && let Some(connection) = room.observer_connections.remove(target)
    {
        let _ = connection.close.send(CloseSignal::GuestRemoved);
    }
    revoke_controller_for_observer_disconnect(registry, session_id, target);
}

/// Withdraws a guest's approval. `removed` is audited when the server does it
/// because the member lost access.
pub(super) fn revoke_guest(
    registry: &mut Registry,
    session_id: &str,
    target: &Target,
    removed: bool,
) {
    let Some(guest) = registry
        .shared
        .get_mut(session_id)
        .and_then(|shared| shared.guests.get_mut(target))
    else {
        return;
    };
    if guest.revoked {
        return;
    }
    guest.revoked = true;
    if removed {
        note(
            registry,
            session_id,
            "terminal_session.removed",
            None,
            &target.user_id,
        );
    }
    drop_target(registry, session_id, target);
    refresh_room(registry, session_id);
}

pub(super) fn is_revoked(registry: &Registry, session_id: &str, target: &Target) -> bool {
    registry
        .shared
        .get(session_id)
        .and_then(|shared| shared.guests.get(target))
        .is_some_and(|guest| guest.revoked)
}

/// Records what a guest may still do after their role was read.
pub(super) fn set_guest_write(
    registry: &mut Registry,
    session_id: &str,
    target: &Target,
    can_write: bool,
) {
    let Some(shared) = registry.shared.get_mut(session_id) else {
        return;
    };
    if let Some(guest) = shared.guests.get_mut(target) {
        guest.can_write = can_write;
    }
    if !can_write {
        let requests: Vec<String> = shared
            .control_requests
            .iter()
            .filter(|(_, r)| r.target == *target)
            .map(|(id, _)| id.clone())
            .collect();
        for request_id in requests {
            end_control_request(registry, session_id, &request_id, "withdrawn");
        }
    }
    refresh_room(registry, session_id);
}

/// One entry per person with a socket; exactly one of them has the keyboard.
fn roster(room: &Room, shared: &SharedRoom) -> Value {
    let holder = room
        .controller_lease
        .as_ref()
        .map(|lease| lease.controller.user_id.as_str());
    let mut participants = vec![json!({"user_id": room.host_user_id,
        "username": shared.host_username, "role": "starter", "can_write": true,
        "controller": holder.is_none()})];
    let mut guests: Vec<_> = shared
        .guests
        .iter()
        .filter(|(target, guest)| !guest.revoked && room.observer_connections.contains_key(*target))
        .collect();
    guests.sort_by_key(|(_, guest)| guest.serial);
    let mut seen = HashSet::new();
    participants.extend(
        guests
            .into_iter()
            .filter(|(target, _)| seen.insert(target.user_id.as_str()))
            .map(|(target, guest)| {
                json!({"user_id": target.user_id, "username": guest.username, "role": "guest",
                    "can_write": guest.can_write,
                    "controller": holder == Some(target.user_id.as_str())})
            }),
    );
    json!({"type": "roster", "participants": participants})
}

/// Brings a v3 room's bookkeeping up to date and tells everybody present when
/// the roster changed. A no-op for v1/v2 rooms.
pub(super) fn refresh_room(registry: &mut Registry, session_id: &str) {
    let (Some(room), Some(shared)) = (
        registry.rooms.get_mut(session_id),
        registry.shared.get_mut(session_id),
    ) else {
        return;
    };
    shared.host_attached |= room.host_connection.is_some();
    for (target, guest) in &mut shared.guests {
        if room.observer_connections.contains_key(target) {
            guest.attached = true;
            guest.idle_since = None;
        } else if guest.idle_since.is_none() {
            guest.idle_since = Some(Instant::now());
        }
    }
    let gone: Vec<String> = shared
        .control_requests
        .iter()
        .filter(|(_, r)| !room.observer_connections.contains_key(&r.target))
        .map(|(id, _)| id.clone())
        .collect();
    let frame = roster(room, shared).to_string();
    let mut slow = Vec::new();
    if frame != shared.last_roster {
        shared.last_roster = frame.clone();
        if let Some(host) = room.host_connection.as_ref() {
            let _ = host.outbound.try_send(frame.clone());
        }
        slow = room
            .observer_connections
            .iter()
            .filter(|(_, c)| c.outbound.try_send(frame.clone()).is_err())
            .map(|(target, _)| target.clone())
            .collect::<Vec<Target>>();
    }
    for target in slow {
        if let Some(connection) = registry
            .rooms
            .get_mut(session_id)
            .and_then(|room| room.observer_connections.remove(&target))
        {
            let _ = connection.close.send(CloseSignal::SessionEnded);
            revoke_controller_for_observer_disconnect(registry, session_id, &target);
        }
    }
    for request_id in gone {
        end_control_request(registry, session_id, &request_id, "withdrawn");
    }
}

/// A new socket needs the roster even when it did not change.
pub(super) fn connected(registry: &mut Registry, session_id: &str) {
    if let Some(shared) = registry.shared.get_mut(session_id) {
        shared.last_roster.clear();
        refresh_room(registry, session_id);
    }
}

/// Tells the asking observer, and the host when it did not answer itself.
fn end_control_request(
    registry: &mut Registry,
    session_id: &str,
    request_id: &str,
    reason: &'static str,
) {
    let Some(request) = registry
        .shared
        .get_mut(session_id)
        .and_then(|shared| shared.control_requests.remove(request_id))
    else {
        return;
    };
    let Some(room) = registry.rooms.get(session_id) else {
        return;
    };
    let event =
        json!({"type": "control_request_ended", "request_id": request_id, "reason": reason})
            .to_string();
    if let Some(observer) = room.observer_connections.get(&request.target) {
        let _ = observer.outbound.try_send(event.clone());
    }
    if matches!(reason, "expired" | "withdrawn")
        && let Some(host) = room.host_connection.as_ref()
    {
        let _ = host.outbound.try_send(event);
    }
}

/// The controller lease is the answer to that person's control request.
pub(super) fn lease_granted(registry: &mut Registry, session_id: &str, controller: &Target) {
    let Some(shared) = registry.shared.get(session_id) else {
        return;
    };
    let asked: Vec<String> = shared
        .control_requests
        .iter()
        .filter(|(_, r)| r.target == *controller)
        .map(|(id, _)| id.clone())
        .collect();
    for request_id in asked {
        end_control_request(registry, session_id, &request_id, "granted");
    }
    let host = registry
        .rooms
        .get(session_id)
        .map(|r| r.host_user_id.clone());
    note(
        registry,
        session_id,
        "terminal_session.control_changed",
        host.as_deref(),
        &controller.user_id,
    );
    refresh_room(registry, session_id);
}

pub(super) fn lease_ended(
    registry: &mut Registry,
    session_id: &str,
    controller: &Target,
    reason: &'static str,
) {
    if !registry.shared.contains_key(session_id) {
        return;
    }
    let Some(host) = registry
        .rooms
        .get(session_id)
        .map(|r| r.host_user_id.clone())
    else {
        return;
    };
    let actor = match reason {
        "revoked" => Some(host.as_str()),
        "expired" => None,
        _ => Some(controller.user_id.as_str()),
    };
    note(
        registry,
        session_id,
        "terminal_session.control_changed",
        actor,
        &host,
    );
    refresh_room(registry, session_id);
}

/// A guest's socket closed for good.
pub(super) async fn guest_left(state: &AppState, vault_id: &str, session_id: &str, user_id: &str) {
    if let Ok(mut registry) = state.collaboration.inner.lock() {
        registry.notes.push(Note {
            vault_id: vault_id.to_owned(),
            session_id: session_id.to_owned(),
            action: "terminal_session.left",
            actor: Some(user_id.to_owned()),
            target: user_id.to_owned(),
        });
    }
    flush_notes(state).await;
}

/// Session, device and membership of the caller, inside the writer transaction
/// the caller keeps until the memory state is changed.
async fn enter(
    state: &AppState,
    headers: &HeaderMap,
    vault_id: &str,
) -> Result<(Transaction<'static, Sqlite>, AuthUser, String, i64), ApiError> {
    require_enabled(state)?;
    let user = current_user(state, headers).await?;
    if !crate::is_canonical_uuid(vault_id) {
        return Err(ApiError::not_found());
    }
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_active_session_device_tx(&mut tx, &user).await?;
    let (role, _, membership_version, vault_state) =
        require_vault_read_tx(&mut tx, &user.user_id, vault_id).await?;
    if vault_state != "active" {
        return Err(ApiError::not_found());
    }
    Ok((tx, user, role, membership_version))
}

fn require_write(role: &str) -> Result<(), ApiError> {
    if role == "viewer" {
        Err(ApiError::forbidden("VAULT_READ_ONLY", "vault is read-only"))
    } else {
        Ok(())
    }
}

/// `Some(may_write)` while this login is signed in and a member; `None` once
/// it is not.
async fn still_member(
    tx: &mut Transaction<'_, Sqlite>,
    auth_session_id: &str,
    user_id: &str,
    device_id: &str,
    vault_id: &str,
) -> Result<Option<bool>, ApiError> {
    let checked = async {
        require_active_collaboration_session_tx(tx, auth_session_id, user_id, device_id).await?;
        require_vault_read_tx(tx, user_id, vault_id).await
    }
    .await;
    match checked {
        Ok((role, _, _, state)) => Ok((state == "active").then_some(role != "viewer")),
        Err(error) if error.status.is_client_error() => Ok(None),
        Err(error) => Err(error),
    }
}

/// Drops the offer when its owner is no longer allowed to offer it.
async fn offer_is_live(
    state: &AppState,
    tx: &mut Transaction<'_, Sqlite>,
    session_id: &str,
) -> Result<bool, ApiError> {
    let owner = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        prune_offers(&mut registry);
        registry.offers.get(session_id).map(|o| {
            (
                o.auth_session_id.clone(),
                o.user_id.clone(),
                o.device_id.clone(),
                o.vault_id.clone(),
            )
        })
    };
    let Some((auth_session, user, device, vault)) = owner else {
        return Ok(false);
    };
    if still_member(tx, &auth_session, &user, &device, &vault).await? == Some(true) {
        return Ok(true);
    }
    state
        .collaboration
        .inner
        .lock()
        .map_err(ApiError::internal)?
        .offers
        .remove(session_id);
    Ok(false)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Offering {
    /// One window of the app, as in host activity.
    client_id: String,
    sessions: Vec<OfferedSession>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct OfferedSession {
    session_id: String,
    host_id: String,
    started_at: String,
    columns: u16,
    rows: u16,
}

/// Replaces what this window of this login offers in this Vault and returns
/// the join requests that wait for it.
pub(crate) async fn put_offers(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
    Json(offering): Json<Offering>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, role, _) = enter(&state, &headers, &vault_id).await?;
    require_write(&role)?;
    let now = Utc::now();
    let mut ids = HashSet::new();
    if offering.sessions.len() > MAX_SESSIONS || !crate::is_canonical_uuid(&offering.client_id) {
        return Err(invalid());
    }
    let mut sessions = Vec::with_capacity(offering.sessions.len());
    for mut session in offering.sessions {
        if !crate::is_canonical_uuid(&session.session_id)
            || !crate::is_canonical_uuid(&session.host_id)
            || !(1..=500).contains(&session.columns)
            || !(1..=300).contains(&session.rows)
            || !ids.insert(session.session_id.clone())
        {
            return Err(invalid());
        }
        session.started_at = DateTime::parse_from_rfc3339(&session.started_at)
            .map_err(|_| invalid())?
            .with_timezone(&Utc)
            .min(now)
            .to_rfc3339_opts(SecondsFormat::Secs, true);
        // Only records of this Vault are ever shown to its members.
        let known: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM record_heads WHERE vault_id=? AND record_id=? AND deleted=0)",
        )
        .bind(&vault_id)
        .bind(&session.host_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if known {
            sessions.push(session);
        }
    }
    let username: String = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(&user.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;

    let mine = |offer: &Offer| {
        offer.vault_id == vault_id
            && offer.auth_session_id == user.session_id
            && offer.client_id == offering.client_id
    };
    let waiting = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        let registry = &mut *registry;
        prune_offers(registry);
        for session in &sessions {
            let id = &session.session_id;
            let taken = registry.offers.get(id).is_some_and(|o| {
                o.vault_id != vault_id || o.user_id != user.user_id || o.device_id != user.device_id
            }) || registry.rooms.get(id).is_some_and(|r| {
                r.vault_id != vault_id
                    || r.host_user_id != user.user_id
                    || r.host_device_id != user.device_id
            });
            if taken {
                return Err(ApiError::conflict(
                    "TERMINAL_SESSION_EXISTS",
                    "terminal session identifier is already in use",
                ));
            }
        }
        if !sessions.is_empty() {
            let windows: HashSet<(&str, &str)> = registry
                .offers
                .values()
                .filter(|o| o.vault_id == vault_id && o.user_id == user.user_id && !mine(o))
                .map(|o| (o.auth_session_id.as_str(), o.client_id.as_str()))
                .collect();
            if windows.len() >= MAX_WINDOWS_PER_USER_VAULT
                || registry.offers.len() + sessions.len() > MAX_OFFERS
            {
                return Err(ApiError::conflict(
                    "TERMINAL_OFFER_LIMIT",
                    "temporary terminal offer capacity is full",
                ));
            }
        }
        registry
            .offers
            .retain(|id, offer| !mine(offer) || sessions.iter().any(|s| s.session_id == *id));
        let expires = Instant::now() + Duration::from_secs(OFFER_SECONDS);
        for session in &sessions {
            let requests = registry
                .offers
                .remove(&session.session_id)
                .map(|o| o.requests)
                .unwrap_or_default();
            registry.offers.insert(
                session.session_id.clone(),
                Offer {
                    vault_id: vault_id.clone(),
                    user_id: user.user_id.clone(),
                    device_id: user.device_id.clone(),
                    auth_session_id: user.session_id.clone(),
                    client_id: offering.client_id.clone(),
                    username: username.clone(),
                    host_id: session.host_id.clone(),
                    started_at: session.started_at.clone(),
                    columns: session.columns,
                    rows: session.rows,
                    expires,
                    requests,
                },
            );
        }
        let mut waiting: Vec<_> = sessions
            .iter()
            .filter_map(|s| {
                registry
                    .offers
                    .get(&s.session_id)
                    .map(|o| (&s.session_id, o))
            })
            .flat_map(|(session_id, offer)| {
                offer
                    .requests
                    .iter()
                    .filter(|(_, r)| r.decision == Decision::Pending && r.expires > Instant::now())
                    .map(move |(id, r)| {
                        (
                            r.serial,
                            r.auth_session_id.clone(),
                            json!({"request_id": id, "session_id": session_id,
                                "user_id": r.user_id, "username": r.username,
                                "device_id": r.device_id, "device_name": r.device_name,
                                "expires_at": r.expires_at}),
                        )
                    })
            })
            .collect();
        waiting.sort_by_key(|(serial, ..)| *serial);
        waiting
    };
    let mut requests = Vec::with_capacity(waiting.len());
    for (_, auth_session, mut request) in waiting {
        let can_write = still_member(
            &mut tx,
            &auth_session,
            request["user_id"].as_str().unwrap_or_default(),
            request["device_id"].as_str().unwrap_or_default(),
            &vault_id,
        )
        .await?;
        if let Some(can_write) = can_write {
            request["can_write"] = json!(can_write);
            requests.push(request);
        }
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(
        json!({"expires_at": in_seconds(OFFER_SECONDS), "requests": requests}),
    ))
}

/// The direct sessions of other members that can be asked to join.
pub(crate) async fn list_offers(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, ..) = enter(&state, &headers, &vault_id).await?;
    let candidates: Vec<String> = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        prune_offers(&mut registry);
        registry
            .offers
            .iter()
            .filter(|(_, o)| o.vault_id == vault_id && o.user_id != user.user_id)
            .map(|(id, _)| id.clone())
            .collect()
    };
    let mut sessions = Vec::new();
    for session_id in candidates {
        if !offer_is_live(&state, &mut tx, &session_id).await? {
            continue;
        }
        let registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        let Some(offer) = registry.offers.get(&session_id) else {
            continue;
        };
        let participants = match (
            registry.rooms.get(&session_id),
            registry.shared.get(&session_id),
        ) {
            (Some(room), Some(shared)) => roster(room, shared)["participants"]
                .as_array()
                .map_or(1, Vec::len),
            _ => 1,
        };
        sessions.push(json!({"session_id": session_id, "host_id": offer.host_id,
            "starter_username": offer.username, "created_at": offer.started_at,
            "columns": offer.columns, "rows": offer.rows, "participants": participants}));
    }
    tx.commit().await.map_err(ApiError::internal)?;
    sessions.sort_by(|a, b| a["created_at"].as_str().cmp(&b["created_at"].as_str()));
    Ok(Json(json!({"sessions": sessions})))
}

pub(crate) async fn request_join(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, ..) = enter(&state, &headers, &vault_id).await?;
    if !offer_is_live(&state, &mut tx, &session_id).await? {
        return Err(ApiError::not_found());
    }
    let (username, device_name): (String, String) = sqlx::query_as(
        "SELECT u.username,d.name FROM users u JOIN devices d ON d.user_id=u.user_id WHERE u.user_id=? AND d.device_id=?",
    )
    .bind(&user.user_id)
    .bind(&user.device_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let answer = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        let registry = &mut *registry;
        prune_offers(registry);
        prune_guests(registry, &session_id);
        let target = Target {
            user_id: user.user_id.clone(),
            device_id: user.device_id.clone(),
        };
        let approved = registry
            .shared
            .get(&session_id)
            .and_then(|shared| shared.guests.get(&target))
            .is_some_and(|guest| !guest.revoked);
        registry.serial += 1;
        let serial = registry.serial;
        let offer = registry
            .offers
            .get_mut(&session_id)
            .filter(|o| o.vault_id == vault_id && o.user_id != user.user_id)
            .ok_or_else(ApiError::not_found)?;
        let now = Instant::now();
        let previous = offer
            .requests
            .iter()
            .filter(|(_, r)| r.user_id == user.user_id && r.expires > now)
            .max_by_key(|(_, r)| r.serial)
            .map(|(id, r)| {
                (
                    id.clone(),
                    r.decision,
                    r.device_id.clone(),
                    r.expires_at.clone(),
                )
            });
        match previous {
            Some((request_id, Decision::Pending, device, expires_at))
                if device == user.device_id =>
            {
                return Ok(Json(
                    json!({"request_id": request_id, "expires_at": expires_at}),
                ));
            }
            // A refusal stands until that request would have expired anyway.
            Some((_, Decision::Denied, ..)) => return Err(busy()),
            _ => {}
        }
        if !approved
            && offer
                .requests
                .values()
                .filter(|r| {
                    r.decision == Decision::Pending && r.expires > now && r.user_id != user.user_id
                })
                .count()
                >= MAX_PENDING_JOINS
        {
            return Err(busy());
        }
        offer.requests.retain(|_, r| r.user_id != user.user_id);
        let request_id = Uuid::new_v4().to_string();
        let expires_at = in_seconds(REQUEST_SECONDS);
        offer.requests.insert(
            request_id.clone(),
            JoinRequest {
                user_id: user.user_id.clone(),
                device_id: user.device_id.clone(),
                auth_session_id: user.session_id.clone(),
                username,
                device_name,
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
        let _ = registry.wake.0.send(offer.auth_session_id.clone());
        json!({"request_id": request_id, "expires_at": expires_at})
    };
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(answer))
}

/// The requester's own request on a live offer of this Vault.
fn own_request<'a>(
    registry: &'a Registry,
    vault_id: &str,
    session_id: &str,
    request_id: &str,
    user: &AuthUser,
) -> Result<&'a JoinRequest, ApiError> {
    registry
        .offers
        .get(session_id)
        .filter(|o| o.vault_id == vault_id)
        .and_then(|o| o.requests.get(request_id))
        .filter(|r| r.user_id == user.user_id && r.device_id == user.device_id)
        .ok_or_else(ApiError::not_found)
}

pub(crate) async fn join_status(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id, request_id)): Path<(String, String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, ..) = enter(&state, &headers, &vault_id).await?;
    if !offer_is_live(&state, &mut tx, &session_id).await? {
        return Err(ApiError::not_found());
    }
    let status = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        prune_offers(&mut registry);
        prune_guests(&mut registry, &session_id);
        let request = own_request(&registry, &vault_id, &session_id, &request_id, &user)?;
        let admitted = registry
            .shared
            .get(&session_id)
            .and_then(|shared| {
                shared.guests.get(&Target {
                    user_id: user.user_id.clone(),
                    device_id: user.device_id.clone(),
                })
            })
            .is_some_and(|guest| !guest.revoked);
        match request.decision {
            Decision::Pending if request.expires > Instant::now() => "pending",
            Decision::Approved if admitted => "approved",
            Decision::Denied => "denied",
            _ => "expired",
        }
    };
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"status": status})))
}

/// Withdraws a pending request, or an approval that was never used. A refused
/// one stays, or withdrawing it would allow asking again at once.
pub(crate) async fn withdraw_join(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id, request_id)): Path<(String, String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (tx, user, ..) = enter(&state, &headers, &vault_id).await?;
    {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        let registry = &mut *registry;
        prune_offers(registry);
        let request = own_request(registry, &vault_id, &session_id, &request_id, &user)?;
        if request.decision != Decision::Denied
            && let Some(offer) = registry.offers.get_mut(&session_id)
        {
            offer.requests.remove(&request_id);
            let _ = registry.wake.0.send(offer.auth_session_id.clone());
        }
        let target = Target {
            user_id: user.user_id.clone(),
            device_id: user.device_id.clone(),
        };
        if registry
            .shared
            .get(&session_id)
            .and_then(|shared| shared.guests.get(&target))
            .is_some_and(|guest| !guest.attached)
        {
            revoke_guest(registry, &session_id, &target, false);
        }
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"withdrawn": true})))
}

/// The refusal of the person whose terminal it is. Answering a request that
/// expired or was withdrawn changes nothing.
pub(crate) async fn deny_join(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id, request_id)): Path<(String, String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, role, _) = enter(&state, &headers, &vault_id).await?;
    require_write(&role)?;
    let requester = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        prune_offers(&mut registry);
        let offer = registry
            .offers
            .get_mut(&session_id)
            .filter(|o| {
                o.vault_id == vault_id && o.user_id == user.user_id && o.device_id == user.device_id
            })
            .ok_or_else(ApiError::not_found)?;
        offer
            .requests
            .get_mut(&request_id)
            .filter(|r| r.decision == Decision::Pending && r.expires > Instant::now())
            .map(|r| {
                r.decision = Decision::Denied;
                r.user_id.clone()
            })
    };
    let denied = requester.is_some();
    if let Some(requester) = requester {
        cloud::audit_tx(
            &mut tx,
            cloud::AuditEntry::vault(&vault_id, "terminal_session.join_denied")
                .connection(&session_id)
                .actor(&user.user_id)
                .detail(format!("user_id={requester}")),
            cloud::now_epoch(),
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"denied": denied})))
}

/// Both people of an approval, checked in the host's writer transaction: the
/// request is pending, of exactly this user and device, for this host's offer,
/// and the requester is still signed in and a member.
async fn check_approval(
    state: &AppState,
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    session_id: &str,
    host: &AuthUser,
    target: &Target,
    request_id: &str,
) -> Result<Approval, ApiError> {
    let auth_session = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        prune_offers(&mut registry);
        pending_request(&registry, vault_id, session_id, host, target, request_id)?
            .auth_session_id
            .clone()
    };
    let can_write = still_member(
        tx,
        &auth_session,
        &target.user_id,
        &target.device_id,
        vault_id,
    )
    .await?
    .ok_or_else(observer_not_authorized)?;
    let username: String = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(&target.user_id)
        .fetch_one(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    Ok(Approval {
        request_id: request_id.to_owned(),
        username,
        can_write,
    })
}

fn pending_request<'a>(
    registry: &'a Registry,
    vault_id: &str,
    session_id: &str,
    host: &AuthUser,
    target: &Target,
    request_id: &str,
) -> Result<&'a JoinRequest, ApiError> {
    registry
        .offers
        .get(session_id)
        .filter(|o| {
            o.vault_id == vault_id
                && o.user_id == host.user_id
                && o.device_id == host.device_id
                && o.expires > Instant::now()
        })
        .and_then(|o| o.requests.get(request_id))
        .filter(|r| {
            r.user_id == target.user_id
                && r.device_id == target.device_id
                && r.decision == Decision::Pending
                && r.expires > Instant::now()
        })
        .ok_or_else(request_unavailable)
}

fn observer_not_authorized() -> ApiError {
    ApiError::forbidden(
        "TERMINAL_OBSERVER_NOT_AUTHORIZED",
        "observer device is not an active Vault member device",
    )
}

/// Turns the request into an approval and records the device in the room.
fn admit_guest(
    registry: &mut Registry,
    session_id: &str,
    target: &Target,
    keybox: Keybox,
    approval: &Approval,
) {
    registry.serial += 1;
    let serial = registry.serial;
    let Some(offer) = registry.offers.get_mut(session_id) else {
        return;
    };
    if let Some(request) = offer.requests.get_mut(&approval.request_id) {
        request.decision = Decision::Approved;
    }
    let (Some(room), Some(shared)) = (
        registry.rooms.get_mut(session_id),
        registry.shared.get_mut(session_id),
    ) else {
        return;
    };
    // A new secret starts new sequences.
    room.keyboxes.insert(target.clone(), keybox);
    room.latest_resize.remove(target);
    room.last_sequences.retain(|(t, _), _| t != target);
    if let Some(connection) = room.observer_connections.remove(target) {
        let _ = connection.close.send(CloseSignal::SessionEnded);
    }
    shared.guests.insert(
        target.clone(),
        Guest {
            username: approval.username.clone(),
            can_write: approval.can_write,
            serial,
            attached: false,
            idle_since: Some(Instant::now()),
            revoked: false,
        },
    );
    let host = room.host_user_id.clone();
    note(
        registry,
        session_id,
        "terminal_session.join_approved",
        Some(&host),
        &target.user_id,
    );
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SharedCreate {
    protocol_version: u8,
    session_id: String,
    expires_at: String,
    observers: Vec<FirstGuest>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FirstGuest {
    user_id: String,
    device_id: String,
    keybox: Keybox,
    join_request_id: String,
}

/// `POST terminal-sessions`. Version 3 has its own request shape; everything
/// else is parsed and answered exactly as before.
pub(crate) async fn create(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
    request: Request,
) -> axum::response::Response {
    use axum::response::IntoResponse;
    let (parts, body) = request.into_parts();
    let whole = Request::from_parts(parts.clone(), body);
    let bytes = match axum::body::Bytes::from_request(whole, &()).await {
        Ok(bytes) => bytes,
        Err(rejection) => return rejection.into_response(),
    };
    let shared = serde_json::from_slice::<Value>(&bytes)
        .is_ok_and(|v| v["protocol_version"] == json!(PROTOCOL_VERSION_V3));
    let request = Request::from_parts(parts, axum::body::Body::from(bytes));
    if !shared {
        return match Json::<CreateSessionRequest>::from_request(request, &()).await {
            Ok(json) => create_session(State(state), headers, Path(vault_id), json)
                .await
                .into_response(),
            Err(rejection) => rejection.into_response(),
        };
    }
    match Json::<SharedCreate>::from_request(request, &()).await {
        Ok(Json(body)) => create_shared(state, headers, vault_id, body)
            .await
            .into_response(),
        Err(rejection) => rejection.into_response(),
    }
}

/// The room for the first approved guest of an offered session.
async fn create_shared(
    state: AppState,
    headers: HeaderMap,
    vault_id: String,
    mut body: SharedCreate,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, host, role, membership_version) = enter(&state, &headers, &vault_id).await?;
    require_write(&role)?;
    if body.protocol_version != PROTOCOL_VERSION_V3
        || !crate::is_canonical_uuid(&body.session_id)
        || body.observers.len() != 1
    {
        return Err(ApiError::invalid_envelope(
            "terminal session request is invalid",
        ));
    }
    let guest = body.observers.remove(0);
    let (_, expires_epoch) = validate_session_expiry_within(&body.expires_at, SESSION_SECONDS)?;
    let target = Target {
        user_id: guest.user_id,
        device_id: guest.device_id,
    };
    let signing_public_key = device_signing_key(&mut tx, &host).await?;
    let approval = check_approval(
        &state,
        &mut tx,
        &vault_id,
        &body.session_id,
        &host,
        &target,
        &guest.join_request_id,
    )
    .await?;
    validate_keybox_context(
        &guest.keybox,
        &vault_id,
        &body.session_id,
        membership_version,
        &host,
        &target,
        &body.expires_at,
        &signing_public_key,
    )?;
    let host_username: String = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(&host.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let session_expires_epoch = access_expiry(&mut tx, &host).await?;
    let room = Room {
        session_id: body.session_id.clone(),
        vault_id: vault_id.clone(),
        membership_version,
        host_user_id: host.user_id.clone(),
        host_device_id: host.device_id.clone(),
        host_signing_public_key: signing_public_key,
        protocol_version: PROTOCOL_VERSION_V3,
        expires_epoch,
        keyboxes: HashMap::new(),
        latest_resize: HashMap::new(),
        host_connection: None,
        observer_connections: HashMap::new(),
        control_epoch: 0,
        controller_lease: None,
        last_sequences: HashMap::new(),
        rate_window_started: Utc::now().timestamp(),
        rate_frames: 0,
        rate_bytes: 0,
        total_bytes: 0,
    };
    let (host_ticket, serial) = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        let registry = &mut *registry;
        prune_expired_rooms_locked(registry, Utc::now().timestamp());
        // Checked again under the lock that records the answer.
        pending_request(
            registry,
            &vault_id,
            &body.session_id,
            &host,
            &target,
            &approval.request_id,
        )?;
        if registry
            .rooms
            .values()
            .filter(|r| r.protocol_version == PROTOCOL_VERSION_V3 && r.host_user_id == host.user_id)
            .count()
            >= MAX_ROOMS_PER_USER
        {
            return Err(collaboration_busy());
        }
        let ticket = install_room_locked(
            registry,
            room,
            &host,
            &state.instance.generation,
            session_expires_epoch,
        )?;
        registry.serial += 1;
        let serial = registry.serial;
        registry.shared.insert(
            body.session_id.clone(),
            SharedRoom {
                expires_at: body.expires_at.clone(),
                host_username,
                serial,
                host_attached: false,
                guests: HashMap::new(),
                control_requests: HashMap::new(),
                bytes_window_started: Utc::now().timestamp(),
                last_roster: String::new(),
            },
        );
        admit_guest(registry, &body.session_id, &target, guest.keybox, &approval);
        (ticket, serial)
    };
    if let Err(error) = tx.commit().await {
        state.collaboration.close_room(&body.session_id);
        return Err(ApiError::internal(error));
    }
    flush_notes(&state).await;
    let manager = state.collaboration.clone();
    let session_id = body.session_id.clone();
    tokio::spawn(async move {
        // A room whose host never arrived must not stay for twelve hours.
        tokio::time::sleep(Duration::from_secs(TICKET_TTL_SECONDS as u64 + 2)).await;
        if let Ok(mut registry) = manager.inner.lock()
            && registry
                .shared
                .get(&session_id)
                .is_some_and(|s| s.serial == serial && !s.host_attached)
        {
            close_room_locked(&mut registry, &session_id);
        }
        let delay = expires_epoch.saturating_sub(Utc::now().timestamp()).max(0) as u64;
        tokio::time::sleep(Duration::from_secs(delay)).await;
        manager.close_expired_room(&session_id);
    });
    Ok(Json(json!({
        "session_id": body.session_id,
        "expires_at": body.expires_at,
        "host_ticket": host_ticket,
        "connect_path": "/collaboration/v1/connect",
    })))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct FurtherGuest {
    user_id: String,
    device_id: String,
    keybox: Keybox,
    join_request_id: String,
}

/// The host's device of a v3 room, its membership unchanged since creation.
fn hosted_room<'a>(
    registry: &'a Registry,
    vault_id: &str,
    session_id: &str,
    host: &AuthUser,
    membership_version: i64,
) -> Result<&'a Room, ApiError> {
    registry
        .rooms
        .get(session_id)
        .filter(|r| {
            r.protocol_version == PROTOCOL_VERSION_V3
                && r.vault_id == vault_id
                && r.host_user_id == host.user_id
                && r.host_device_id == host.device_id
                && r.membership_version == membership_version
                && r.expires_epoch > Utc::now().timestamp()
        })
        .ok_or_else(ApiError::not_found)
}

/// Lets a further approved person into a running v3 room.
pub(crate) async fn add_observer(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id)): Path<(String, String)>,
    Json(request): Json<FurtherGuest>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, host, role, membership_version) = enter(&state, &headers, &vault_id).await?;
    require_write(&role)?;
    let target = Target {
        user_id: request.user_id,
        device_id: request.device_id,
    };
    let (expires_at, signing_public_key, repeated) = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        prune_guests(&mut registry, &session_id);
        let room = hosted_room(&registry, &vault_id, &session_id, &host, membership_version)?;
        let shared = registry
            .shared
            .get(&session_id)
            .ok_or_else(ApiError::not_found)?;
        // The same answer sent again after a lost response.
        let repeated = room
            .keyboxes
            .get(&target)
            .is_some_and(|k| k.signature == request.keybox.signature)
            && shared.guests.get(&target).is_some_and(|g| !g.revoked)
            && registry
                .offers
                .get(&session_id)
                .and_then(|o| o.requests.get(&request.join_request_id))
                .is_some_and(|r| r.decision == Decision::Approved);
        (
            shared.expires_at.clone(),
            room.host_signing_public_key.clone(),
            repeated,
        )
    };
    let answer = json!({"session_id": session_id, "expires_at": expires_at});
    if repeated {
        return Ok(Json(answer));
    }
    let approval = check_approval(
        &state,
        &mut tx,
        &vault_id,
        &session_id,
        &host,
        &target,
        &request.join_request_id,
    )
    .await?;
    validate_keybox_context(
        &request.keybox,
        &vault_id,
        &session_id,
        membership_version,
        &host,
        &target,
        &expires_at,
        &signing_public_key,
    )?;
    {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        hosted_room(&registry, &vault_id, &session_id, &host, membership_version)?;
        pending_request(
            &registry,
            &vault_id,
            &session_id,
            &host,
            &target,
            &approval.request_id,
        )?;
        let others = registry.shared.get(&session_id).map_or(0, |shared| {
            shared
                .guests
                .iter()
                .filter(|(t, g)| !g.revoked && **t != target)
                .count()
        });
        if others >= MAX_OBSERVERS {
            return Err(ApiError::conflict(
                "TERMINAL_OBSERVER_LIMIT",
                "this terminal session has no free place",
            ));
        }
        admit_guest(
            &mut registry,
            &session_id,
            &target,
            request.keybox,
            &approval,
        );
    }
    tx.commit().await.map_err(ApiError::internal)?;
    flush_notes(&state).await;
    Ok(Json(answer))
}

/// A connected guest who may write asks the host for the keyboard.
pub(crate) async fn request_control(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, role, membership_version) = enter(&state, &headers, &vault_id).await?;
    require_write(&role)?;
    let username: String = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
        .bind(&user.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let target = Target {
        user_id: user.user_id.clone(),
        device_id: user.device_id.clone(),
    };
    let (request_id, expires_at, new) = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        let registry = &mut *registry;
        let room = registry
            .rooms
            .get(&session_id)
            .filter(|r| {
                r.protocol_version == PROTOCOL_VERSION_V3
                    && r.vault_id == vault_id
                    && r.membership_version == membership_version
                    && r.expires_epoch > Utc::now().timestamp()
                    && r.keyboxes.contains_key(&target)
            })
            .ok_or_else(ApiError::not_found)?;
        if is_revoked(registry, &session_id, &target) {
            return Err(ApiError::not_found());
        }
        let shared = registry
            .shared
            .get_mut(&session_id)
            .ok_or_else(ApiError::not_found)?;
        let (Some(host), true) = (
            room.host_connection.as_ref(),
            room.observer_connections.contains_key(&target),
        ) else {
            return Err(ApiError::conflict(
                "TERMINAL_OBSERVER_NOT_CONNECTED",
                "control can only be requested while watching the session",
            ));
        };
        if room
            .controller_lease
            .as_ref()
            .is_some_and(|lease| lease.controller == target)
        {
            return Err(ApiError::conflict(
                "TERMINAL_CONTROLLER_LEASE_ACTIVE",
                "a controller lease is already active",
            ));
        }
        let now = Instant::now();
        let pending = shared
            .control_requests
            .iter()
            .find(|(_, r)| r.target.user_id == user.user_id && r.expires > now)
            .map(|(id, _)| id.clone());
        match pending {
            Some(id) => (id, None, false),
            None => {
                let request_id = Uuid::new_v4().to_string();
                let expires_at = in_seconds(REQUEST_SECONDS);
                let _ = host.outbound.try_send(
                    json!({"type": "control_request", "request_id": request_id,
                        "user_id": user.user_id, "device_id": user.device_id,
                        "username": username, "expires_at": expires_at})
                    .to_string(),
                );
                shared.control_requests.insert(
                    request_id.clone(),
                    ControlRequest {
                        target,
                        expires: now + Duration::from_secs(REQUEST_SECONDS),
                    },
                );
                (request_id, Some(expires_at), true)
            }
        }
    };
    tx.commit().await.map_err(ApiError::internal)?;
    // A repeated call reports what is left of the first one.
    let expires_at = expires_at.unwrap_or_else(|| {
        let left = state
            .collaboration
            .inner
            .lock()
            .ok()
            .and_then(|registry| {
                registry
                    .shared
                    .get(&session_id)
                    .and_then(|s| s.control_requests.get(&request_id))
                    .map(|r| r.expires.saturating_duration_since(Instant::now()))
            })
            .unwrap_or_default();
        in_seconds(left.as_secs())
    });
    if new {
        let manager = state.collaboration.clone();
        let timer_session = session_id.clone();
        let timer_request = request_id.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs(REQUEST_SECONDS)).await;
            manager.expire_control_request(&timer_session, &timer_request);
        });
    }
    Ok(Json(
        json!({"request_id": request_id, "expires_at": expires_at}),
    ))
}

impl CollaborationState {
    pub(super) fn expire_control_request(&self, session_id: &str, request_id: &str) {
        if let Ok(mut registry) = self.inner.lock()
            && registry
                .shared
                .get(session_id)
                .and_then(|s| s.control_requests.get(request_id))
                .is_some_and(|r| r.expires <= Instant::now())
        {
            end_control_request(&mut registry, session_id, request_id, "expired");
        }
    }
}

pub(crate) async fn withdraw_control(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id, request_id)): Path<(String, String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (tx, user, ..) = enter(&state, &headers, &vault_id).await?;
    {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        let own = registry
            .rooms
            .get(&session_id)
            .is_some_and(|r| r.vault_id == vault_id)
            && registry
                .shared
                .get(&session_id)
                .and_then(|s| s.control_requests.get(&request_id))
                .is_some_and(|r| {
                    r.target.user_id == user.user_id && r.target.device_id == user.device_id
                });
        if !own {
            return Err(ApiError::not_found());
        }
        end_control_request(&mut registry, &session_id, &request_id, "withdrawn");
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"withdrawn": true})))
}

pub(crate) async fn deny_control(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, session_id, request_id)): Path<(String, String, String)>,
) -> Result<Json<Value>, ApiError> {
    let (tx, host, role, membership_version) = enter(&state, &headers, &vault_id).await?;
    require_write(&role)?;
    let denied = {
        let mut registry = state
            .collaboration
            .inner
            .lock()
            .map_err(ApiError::internal)?;
        hosted_room(&registry, &vault_id, &session_id, &host, membership_version)?;
        let pending = registry
            .shared
            .get(&session_id)
            .and_then(|s| s.control_requests.get(&request_id))
            .is_some_and(|r| r.expires > Instant::now());
        if pending {
            end_control_request(&mut registry, &session_id, &request_id, "denied");
        }
        pending
    };
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"denied": denied})))
}

#[cfg(test)]
#[path = "terminal_offers_tests.rs"]
mod tests;
