//! REST endpoints of the data plane (protocol §4.3–§4.6):
//! `POST/GET /api/v1/remote/links`, `DELETE /api/v1/remote/links/{id}` and
//! `POST /api/v1/remote/desktop-tickets`.

use axum::{
    Json,
    body::Bytes,
    extract::{Path, State},
    http::{HeaderMap, StatusCode},
    response::{IntoResponse, Response},
};
use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;
use zeroize::Zeroizing;

use super::{
    DesktopSpec, OpenError, OpenRequest,
    limits::{
        DESKTOP_TICKETS_PER_USER_PER_MINUTE, LINKS_PER_PAIR_PER_MINUTE, LINKS_PER_USER_PER_MINUTE,
        RATE_WINDOW_SECONDS,
    },
    socket::refresh_expiry,
    supervise_pending, ts,
};
use crate::{
    ApiError, AppState,
    remote_access::{
        control::{disabled, is_instance_id},
        tickets::{TICKET_TTL_SECONDS, is_ticket},
    },
    remote_contracts::{
        DESKTOP_CONNECT_PATH, LINK_CONNECT_PATH, LinkOffer, OfferRequester, Principal,
        RequesterKind, RouteError, Terminator,
    },
};

fn invalid_request() -> ApiError {
    ApiError::bad_request(
        "REMOTE_INVALID_REQUEST",
        "the remote access request is malformed",
    )
}

fn route_error(error: RouteError) -> ApiError {
    let message = match error {
        RouteError::Disabled => "remote access is not enabled on this server",
        RouteError::NotFound => "the device was not found",
        RouteError::Loop => "a device cannot open a link to itself",
        RouteError::Offline => "the device is offline",
        RouteError::RemoteAccessOff => "the device does not accept remote access",
        RouteError::InstanceGone => "the instance is not connected",
        RouteError::FeatureMissing => "the device does not offer this feature",
        RouteError::Limit => "too many remote links are open",
        RouteError::Busy => "remote access capacity is temporarily full",
    };
    ApiError::new(error.status(), error.code(), message)
}

fn open_error(error: OpenError) -> ApiError {
    match error {
        OpenError::Route(error) => route_error(error),
        OpenError::PendingGone => ApiError::conflict(
            "REMOTE_LINK_PENDING_GONE",
            "the link of this request is no longer pending",
        ),
        OpenError::InvalidRequest => invalid_request(),
    }
}

fn rate_limited(retry_after: u64) -> ApiError {
    ApiError::new(
        StatusCode::TOO_MANY_REQUESTS,
        "REMOTE_RATE_LIMITED",
        "too many remote links were requested",
    )
    .with_retry_after(retry_after)
}

fn link_not_found() -> ApiError {
    ApiError::new(
        StatusCode::NOT_FOUND,
        "REMOTE_LINK_NOT_FOUND",
        "the link was not found",
    )
}

fn principal(user: &crate::auth::AuthUser) -> Principal {
    Principal {
        user_id: user.user_id.clone(),
        device_id: user.device_id.clone(),
        session_id: user.session_id.clone(),
    }
}

fn optional_instance(value: Option<String>) -> Result<Option<String>, ApiError> {
    match value {
        None => Ok(None),
        Some(value) if is_instance_id(&value) => Ok(Some(value)),
        Some(_) => Err(invalid_request()),
    }
}

fn parse_uuid(value: &str) -> Result<Uuid, ApiError> {
    if !crate::is_canonical_uuid(value) {
        return Err(invalid_request());
    }
    Uuid::parse_str(value).map_err(|_| invalid_request())
}

/// A ticket's expiry: 30 s, capped by the login session's refresh expiry.
fn ticket_expiry(now: i64, refresh: Option<i64>) -> Option<i64> {
    let expires_at = now.saturating_add(TICKET_TTL_SECONDS).min(refresh?);
    (expires_at > now).then_some(expires_at)
}

fn expiry_text(expires_at: i64) -> Result<String, ApiError> {
    DateTime::<Utc>::from_timestamp(expires_at, 0)
        .map(ts)
        .ok_or_else(|| ApiError::internal("ticket expiry"))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LinkRequest {
    target_device_id: String,
    #[serde(default)]
    target_instance_id: Option<String>,
    #[serde(default)]
    requester_instance_id: Option<String>,
    request_id: String,
}

pub(crate) async fn create_link(
    State(state): State<AppState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response, ApiError> {
    let registry = state.remote_links.inner().clone();
    if !registry.enabled() {
        return Err(disabled());
    }
    let user = crate::current_user(&state, &headers).await?;
    let request: LinkRequest = serde_json::from_slice(&body).map_err(|_| invalid_request())?;
    parse_uuid(&request.target_device_id)?;
    crate::business::access::target(&state,&user.user_id,&request.target_device_id).await?;
    let request_id = parse_uuid(&request.request_id)?;
    let target_instance_id = optional_instance(request.target_instance_id)?;
    let requester_instance_id = optional_instance(request.requester_instance_id)?;
    let caller = principal(&user);
    let now = Utc::now().timestamp();
    let user_key = format!("links:user:{}", caller.user_id);
    let pair_key = format!(
        "links:pair:{}:{}:{}",
        caller.user_id, caller.device_id, request.target_device_id
    );
    registry
        .rate()
        .check_all(
            &[
                (&user_key, LINKS_PER_USER_PER_MINUTE),
                (&pair_key, LINKS_PER_PAIR_PER_MINUTE),
            ],
            RATE_WINDOW_SECONDS,
            now,
        )
        .map_err(rate_limited)?;
    let target = registry
        .router()
        .resolve_target(
            &caller,
            &request.target_device_id,
            target_instance_id.as_deref(),
            Terminator::Device,
        )
        .map_err(route_error)?;
    let requester_expires_at = ticket_expiry(now, refresh_expiry(&state, &caller).await?)
        .ok_or_else(ApiError::unauthorized)?;
    let target_expires_at = ticket_expiry(
        now,
        refresh_expiry(&state, &super::target_principal(&target)).await?,
    )
    .ok_or(RouteError::Offline)
    .map_err(route_error)?;
    let opened = registry
        .open(
            OpenRequest {
                principal: caller.clone(),
                requester_instance_id: requester_instance_id.clone(),
                target,
                terminator: Terminator::Device,
                request_id,
                requester_ticket_expires_at: requester_expires_at,
                target_ticket_expires_at: target_expires_at,
                desktop: None,
            },
            now,
        )
        .map_err(open_error)?;
    if let Some(target_ticket) = opened.offer.clone() {
        let offer = LinkOffer {
            link_id: opened.link_id,
            requester: OfferRequester {
                device_id: caller.device_id.clone(),
                instance_id: requester_instance_id,
                kind: RequesterKind::Device,
            },
            terminator: Terminator::Device,
            target: opened.target.clone(),
            target_ticket,
            expires_at: target_expires_at,
        };
        if let Err(error) = registry.router().deliver_offer(offer) {
            registry.abort(opened.link_id, &caller.user_id, request_id);
            return Err(route_error(error));
        }
    }
    if let Some(paired_rx) = opened.paired_rx {
        tokio::spawn(supervise_pending(
            state.clone(),
            registry.clone(),
            opened.link_id,
            opened.close_rx,
            opened.deadline_rx,
            paired_rx,
            Terminator::Device,
        ));
    }
    tracing::info!(
        link_id = %opened.link_id,
        requester_device_id = %caller.device_id,
        target_device_id = %opened.target.device_id,
        repeat = opened.repeat,
        "remote link requested"
    );
    Ok((
        StatusCode::CREATED,
        Json(json!({
            "link_id": opened.link_id,
            "ticket": opened.ticket,
            "expires_at": expiry_text(requester_expires_at)?,
            "connect_path": LINK_CONNECT_PATH,
            "terminator": Terminator::Device,
            "target": {
                "device_id": opened.target.device_id,
                "instance_id": opened.target.instance_id,
            },
        })),
    )
        .into_response())
}

pub(crate) async fn list_links(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let registry = state.remote_links.inner().clone();
    if !registry.enabled() {
        return Err(disabled());
    }
    let user = crate::current_user(&state, &headers).await?;
    Ok(Json(json!({ "links": registry.list(&principal(&user)) })))
}

pub(crate) async fn delete_link(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(link_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    let registry = state.remote_links.inner().clone();
    if !registry.enabled() {
        return Err(disabled());
    }
    let user = crate::current_user(&state, &headers).await?;
    let Ok(link_id) = parse_uuid(&link_id) else {
        return Err(link_not_found());
    };
    if registry.delete(&principal(&user), link_id) {
        tracing::info!(link_id = %link_id, device_id = %user.device_id, "remote link deleted");
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(link_not_found())
    }
}

// No `Debug`: it carries the server grant token.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct DesktopTicketRequest {
    target_device_id: String,
    #[serde(default)]
    target_instance_id: Option<String>,
    server_grant: String,
    protocol: String,
    request_id: String,
}

impl Drop for DesktopTicketRequest {
    fn drop(&mut self) {
        zeroize::Zeroize::zeroize(&mut self.server_grant);
    }
}

pub(crate) async fn create_desktop_ticket(
    State(state): State<AppState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response, ApiError> {
    let registry = state.remote_links.inner().clone();
    if !registry.enabled() {
        return Err(disabled());
    }
    if !registry.server_desktop_available() {
        return Err(route_error(RouteError::FeatureMissing));
    }
    let user = crate::current_user(&state, &headers).await?;
    let mut request: DesktopTicketRequest =
        serde_json::from_slice(&body).map_err(|_| invalid_request())?;
    parse_uuid(&request.target_device_id)?;
    crate::business::access::target(&state,&user.user_id,&request.target_device_id).await?;
    let request_id = parse_uuid(&request.request_id)?;
    let target_instance_id = optional_instance(request.target_instance_id.take())?;
    if !is_ticket(&request.server_grant) || !matches!(request.protocol.as_str(), "rdp" | "vnc") {
        return Err(invalid_request());
    }
    let caller = principal(&user);
    let now = Utc::now().timestamp();
    let user_key = format!("desktop:user:{}", caller.user_id);
    registry
        .rate()
        .check_all(
            &[(&user_key, DESKTOP_TICKETS_PER_USER_PER_MINUTE)],
            RATE_WINDOW_SECONDS,
            now,
        )
        .map_err(rate_limited)?;
    let target = registry
        .router()
        .resolve_target(
            &caller,
            &request.target_device_id,
            target_instance_id.as_deref(),
            Terminator::Server,
        )
        .map_err(route_error)?;
    let expires_at = ticket_expiry(now, refresh_expiry(&state, &caller).await?)
        .ok_or_else(ApiError::unauthorized)?;
    let opened = registry
        .open(
            OpenRequest {
                principal: caller.clone(),
                requester_instance_id: None,
                target,
                terminator: Terminator::Server,
                request_id,
                requester_ticket_expires_at: expires_at,
                target_ticket_expires_at: expires_at,
                desktop: Some(DesktopSpec {
                    protocol: request.protocol.clone(),
                    server_grant: Some(Zeroizing::new(std::mem::take(&mut request.server_grant))),
                }),
            },
            now,
        )
        .map_err(open_error)?;
    if let Some(paired_rx) = opened.paired_rx {
        tokio::spawn(supervise_pending(
            state.clone(),
            registry.clone(),
            opened.link_id,
            opened.close_rx,
            opened.deadline_rx,
            paired_rx,
            Terminator::Server,
        ));
    }
    tracing::info!(
        link_id = %opened.link_id,
        requester_device_id = %caller.device_id,
        target_device_id = %opened.target.device_id,
        repeat = opened.repeat,
        "remote desktop bridge requested"
    );
    Ok((
        StatusCode::CREATED,
        Json(json!({
            "ticket": opened.ticket,
            "expires_at": expiry_text(expires_at)?,
            "connect_path": DESKTOP_CONNECT_PATH,
        })),
    )
        .into_response())
}
