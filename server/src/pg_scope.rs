//! The restricted PostgreSQL runtime accepts only explicitly supported operations.

use crate::{ApiError, AppState, is_canonical_uuid, network_protection};
use axum::{
    extract::Request,
    http::{Method, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
};
use uuid::Uuid;

#[cfg(test)]
mod remote_access_tests;
#[cfg(test)]
mod tests;

pub(super) async fn guard_pg_sync_scope(
    axum::extract::State(state): axum::extract::State<AppState>,
    request: Request,
    next: Next,
) -> Response {
    if !state.pg_sync_only || pg_sync_route_is_supported(request.method(), request.uri().path()) {
        return next.run(request).await;
    }
    ApiError::new(
        StatusCode::SERVICE_UNAVAILABLE,
        "PG_SYNC_SCOPE_LIMITED",
        "this PostgreSQL sync-core runtime does not provide this API operation",
    )
    .into_response()
}

pub(super) fn pg_sync_route_is_supported(method: &Method, path: &str) -> bool {
    if pg_web_fallback_request_is_supported(method, path) {
        return true;
    }
    // Relay is enabled in PG only through its shared ticket/session/lease
    // repository. Match the raw paths and methods exactly so adjacent routes
    // and malformed separators remain closed.
    if path == "/api/v1/relay/tickets" {
        return method == Method::POST;
    }
    if path == "/api/v1/devices/redaction-capabilities" || path == "/api/v1/devices/activity" {
        return method == Method::PUT;
    }
    if let Some(suffix) = path.strip_prefix("/api/v1/devices/") {
        if let Some(device_id) = suffix.strip_suffix("/sign-out") {
            return method == Method::POST && !device_id.is_empty() && !device_id.contains('/');
        }
    }
    if path == "/relay/v1/connect" || path == "/desktop/v1/connect" {
        return method == Method::GET;
    }
    if path == "/api/v1/admin/workspace-agents" {
        return method == Method::GET || method == Method::POST;
    }
    if path == "/api/v1/admin/sync-policy" {
        return method == Method::GET || method == Method::PUT;
    }
    if path == "/api/v1/admin/metrics" {
        return method == Method::GET;
    }
    if path == "/api/v1/admin/metrics-credential" {
        return method == Method::GET || method == Method::POST || method == Method::DELETE;
    }
    if path == "/api/v1/admin/backup-replication" {
        return method == Method::GET;
    }
    if path == "/api/v1/admin/backup-replication/preflight" {
        return method == Method::POST;
    }
    // Notification tickets and WebSockets have shared PG implementations;
    // keep these exact paths explicit so adjacent API paths stay fail-closed.
    if path == "/api/v1/notifications/tickets" {
        return method == Method::POST;
    }
    if path == "/api/v1/notifications" {
        return method == Method::GET;
    }
    // Keep these parameterized routes exact in the raw URI path. The generic
    // segment matcher below filters empty segments for several older routes;
    // doing that here would also admit duplicate separators and trailing `/`.
    const PUSH_ENDPOINT_PREFIX: &str = "/api/v1/notifications/push-endpoints/";
    if let Some(suffix) = path.strip_prefix(PUSH_ENDPOINT_PREFIX) {
        let endpoint_segments: Vec<_> = suffix.split('/').collect();
        return match (method, endpoint_segments.as_slice()) {
            (&Method::PUT, [device_id]) => !device_id.is_empty(),
            (&Method::DELETE, [device_id, provider]) => {
                !device_id.is_empty() && !provider.is_empty()
            }
            _ => false,
        };
    }
    const VAULT_PRESENCE_PREFIX: &str = "/api/v1/vaults/";
    if path.ends_with("/presence")
        && let Some(suffix) = path.strip_prefix(VAULT_PRESENCE_PREFIX)
    {
        let endpoint_segments: Vec<_> = suffix.split('/').collect();
        return match (method, endpoint_segments.as_slice()) {
            (&Method::GET | &Method::POST, [vault_id, "presence"]) => !vault_id.is_empty(),
            _ => false,
        };
    }
    // Record purge and its per-tombstone consent are admitted only on their
    // exact PostgreSQL-backed routes. Keep raw path validation here rather than in
    // the generic segment matcher below, which intentionally normalizes
    // empty path segments for older routes.
    const RECORD_PURGE_PREFIX: &str = "/api/v1/vaults/";
    if let Some(suffix) = path.strip_prefix(RECORD_PURGE_PREFIX)
        && suffix
            .split('/')
            .any(|segment| segment == "purge" || segment == "automatic-purge")
    {
        return matches!(
            (method, suffix.split('/').collect::<Vec<_>>().as_slice()),
            (&Method::POST, [vault_id, "records", record_id, "purge"])
                | (&Method::PUT, [vault_id, "records", record_id, "automatic-purge"])
                if !vault_id.is_empty() && !record_id.is_empty()
        );
    }
    let segments: Vec<_> = path
        .split('/')
        .filter(|segment| !segment.is_empty())
        .collect();
    if segments.as_slice() == ["api", "v1", "audit"] {
        return method == Method::GET && path == "/api/v1/audit";
    }
    if segments.as_slice() == ["api", "v1", "admin", "audit"] {
        return method == Method::GET && path == "/api/v1/admin/audit";
    }
    if segments.as_slice() == ["api", "v1", "admin", "overview"] {
        return method == Method::GET && path == "/api/v1/admin/overview";
    }
    if segments.as_slice() == ["api", "v1", "admin", "push-health"] {
        return method == Method::GET && path == "/api/v1/admin/push-health";
    }
    if segments.as_slice() == ["api", "v1", "admin", "accounts"] {
        return method == Method::GET && path == "/api/v1/admin/accounts";
    }
    const ADMIN_VAULTS_PATH: &str = "/api/v1/admin/vaults";
    if path == ADMIN_VAULTS_PATH {
        return method == Method::GET;
    }
    if let Some(suffix) = path.strip_prefix("/api/v1/admin/vaults/") {
        let vault_segments: Vec<_> = suffix.split('/').collect();
        return matches!((method, vault_segments.as_slice()),
            (&Method::PUT, [vault_id, "quota"]) if !vault_id.is_empty()
        );
    }
    const ADMIN_INVITATIONS_PATH: &str = "/api/v1/admin/account-invitations";
    if path == ADMIN_INVITATIONS_PATH {
        return method == Method::GET || method == Method::POST;
    }
    if let Some(suffix) = path.strip_prefix("/api/v1/admin/account-invitations/") {
        let invitation_segments: Vec<_> = suffix.split('/').collect();
        return matches!((method, invitation_segments.as_slice()),
            (&Method::POST, [invitation_id, "revoke"]) if !invitation_id.is_empty()
        );
    }
    const ADMIN_ACCOUNTS_PREFIX: &str = "/api/v1/admin/accounts/";
    if let Some(suffix) = path.strip_prefix(ADMIN_ACCOUNTS_PREFIX) {
        let account_segments: Vec<_> = suffix.split('/').collect();
        return match (method, account_segments.as_slice()) {
            (&Method::GET, [user_id, "sessions"])
            | (&Method::PUT, [user_id, "status"])
            | (&Method::POST, [user_id, "sessions", "revoke"]) => !user_id.is_empty(),
            (&Method::POST, [user_id, "sessions", session_id, "revoke"]) => {
                !user_id.is_empty() && !session_id.is_empty()
            }
            _ => false,
        };
    }
    if segments.as_slice() == ["api", "v1", "admin", "jobs"] {
        return path == "/api/v1/admin/jobs" && (method == Method::GET || method == Method::POST);
    }
    const ADMIN_RESTORE_STAGE_PREFIX: &str = "/api/v1/admin/restore-stages/";
    if let Some(suffix) = path.strip_prefix(ADMIN_RESTORE_STAGE_PREFIX) {
        return matches!((method, suffix.split('/').collect::<Vec<_>>().as_slice()),
            (&Method::POST, [job_id, "discard"]) if is_canonical_uuid(job_id)
        );
    }
    if segments.as_slice() == ["api", "v1", "admin", "restore-sources"] {
        return path == "/api/v1/admin/restore-sources" && method == Method::GET;
    }
    if segments.as_slice() == ["api", "v1", "admin", "backup-status"] {
        return path == "/api/v1/admin/backup-status" && method == Method::GET;
    }
    if segments.as_slice() == ["api", "v1", "admin", "backup-schedule"] {
        return path == "/api/v1/admin/backup-schedule"
            && (method == Method::GET || method == Method::PUT);
    }
    if network_protection::admin_path(path) {
        return match path {
            "/api/v1/admin/security-policy" => method == Method::GET || method == Method::PUT,
            "/api/v1/admin/security-policy/bans" => method == Method::GET,
            "/api/v1/admin/security-policy/bans/unblock" => method == Method::POST,
            _ => false,
        };
    }
    if let Some(operation) = path.strip_prefix("/api/v1/auth/cli-device/") {
        return match (method, operation) {
            (&Method::POST, "start" | "inspect" | "approve" | "poll") => true,
            (&Method::GET, "session" | "sessions") | (&Method::DELETE, "session") => true,
            (&Method::DELETE, path) => path
                .strip_prefix("sessions/")
                .is_some_and(|id| Uuid::parse_str(id).is_ok()),
            _ => false,
        };
    }
    if path == "/api/v1/auth/password-device" {
        return method == Method::POST;
    }
    if path == "/api/v1/auth/password-keyring" {
        return method == Method::GET || method == Method::PUT || method == Method::POST;
    }
    match (method, segments.as_slice()) {
        (&Method::GET, ["health", "live" | "ready"])
        | (&Method::GET, ["api", "v1", "instance"])
        | (&Method::POST, ["api", "v1", "auth", "prelogin"])
        | (&Method::POST, ["api", "v1", "auth", "register"])
        | (&Method::POST, ["api", "v1", "auth", "login"])
        | (&Method::POST, ["api", "v1", "auth", "login", "mfa"])
        | (&Method::GET, ["api", "v1", "auth", "mfa"])
        | (&Method::POST, ["api", "v1", "auth", "mfa", "totp", "setup"])
        | (&Method::POST, ["api", "v1", "auth", "mfa", "totp", "confirm"])
        | (&Method::POST, ["api", "v1", "auth", "mfa", "recovery-codes"])
        | (&Method::DELETE, ["api", "v1", "auth", "mfa", "totp"])
        | (&Method::POST, ["api", "v1", "auth", "password-change"])
        | (&Method::POST, ["api", "v1", "auth", "refresh"])
        | (&Method::POST, ["api", "v1", "auth", "logout"])
        | (&Method::GET, ["api", "v1", "audit"])
        | (&Method::PUT, ["api", "v1", "auth", "recovery"])
        | (&Method::DELETE, ["api", "v1", "auth", "recovery"])
        | (&Method::GET, ["api", "v1", "auth", "recovery", "contexts"])
        | (&Method::PUT, ["api", "v1", "auth", "recovery", "key-envelopes"])
        | (&Method::POST, ["api", "v1", "auth", "recovery", "start"])
        | (&Method::POST, ["api", "v1", "auth", "recovery", "inspect"])
        | (&Method::POST, ["api", "v1", "auth", "recovery", "complete"])
        | (&Method::POST, ["api", "v1", "account", "delete"])
        | (&Method::POST, ["api", "v1", "account", "delete", "cancel"])
        | (&Method::GET, ["api", "v1", "me"])
        | (&Method::GET, ["api", "v1", "devices"])
        | (&Method::POST, ["api", "v1", "devices"])
        | (&Method::PUT, ["api", "v1", "devices", "capabilities"])
        | (&Method::POST, ["api", "v1", "devices", _, "revoke"])
        | (&Method::GET, ["api", "v1", "vaults"])
        | (&Method::POST, ["api", "v1", "vaults"])
        | (&Method::GET, ["api", "v1", "vaults", _, "members"])
        | (&Method::GET, ["api", "v1", "vaults", _, "devices"])
        | (&Method::POST, ["api", "v1", "vaults", _, "invitations"])
        | (&Method::POST, ["api", "v1", "invitations", "accept"])
        | (&Method::POST, ["api", "v1", "vaults", _, "keys", "rotate"])
        | (&Method::POST, ["api", "v1", "vaults", _, "ownership", "transfer"])
        | (&Method::DELETE, ["api", "v1", "vaults", _])
        | (&Method::POST, ["api", "v1", "vaults", _, "deletion", "cancel"])
        | (&Method::GET, ["api", "v1", "vaults", _, "membership"])
        | (&Method::POST, ["api", "v1", "vaults", _, "sync", "push"])
        | (&Method::POST, ["api", "v1", "vaults", _, "uploads", "init"])
        | (&Method::PUT, ["api", "v1", "uploads", _, "chunks", _])
        | (&Method::POST, ["api", "v1", "uploads", _, "complete"])
        | (&Method::GET, ["api", "v1", "vaults", _, "objects", _])
        | (&Method::GET, ["api", "v1", "vaults", _, "changes"])
        | (&Method::POST, ["api", "v1", "vaults", _, "snapshots"])
        | (&Method::GET, ["api", "v1", "snapshots", _])
        | (&Method::GET, ["api", "v1", "vaults", _, "revisions"])
        | (&Method::GET, ["api", "v1", "vaults", _, "revisions", _])
        | (&Method::GET, ["api", "v1", "vaults", _, "records", _, "revisions"])
        | (&Method::GET, ["api", "v1", "vaults", _, "conflicts"])
        | (&Method::POST, ["api", "v1", "vaults", _, "conflicts"])
        | (&Method::GET, ["api", "v1", "vaults", _, "conflict-changes"])
        | (&Method::POST, ["api", "v1", "vaults", _, "conflicts", _, "resolve"]) => true,
        _ => false,
    }
}

fn pg_web_fallback_request_is_supported(method: &Method, path: &str) -> bool {
    if method != Method::GET && method != Method::HEAD {
        return false;
    }
    // Static assets and Flutter SPA routes are public read-only resources.
    // Keep API, health, Relay, and collaboration namespaces out of the
    // fallback path so unsupported operations remain fail-closed and a
    // WebSocket endpoint can never be interpreted as a page request.
    ![
        "/api",
        "/health",
        "/relay",
        "/collaboration",
        "/gateway",
        "/desktop",
        "/cloud-ssh",
        "/remote",
    ]
    .iter()
    .any(|prefix| {
        path == *prefix
            || path
                .strip_prefix(*prefix)
                .is_some_and(|suffix| suffix.starts_with('/'))
    })
}
