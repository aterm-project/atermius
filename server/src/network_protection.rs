use std::net::{IpAddr, SocketAddr};

use axum::{
    extract::{ConnectInfo, Request, State},
    http::{Method, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
};
use chrono::Utc;
use ipnet::IpNet;

use crate::{ApiError, AppState, device_activity, error::ErrorCode};

const SECURITY_PATH: &str = "/api/v1/admin/security-policy";

pub(crate) fn admin_path(path: &str) -> bool {
    matches!(
        path,
        SECURITY_PATH
            | "/api/v1/admin/security-policy/bans"
            | "/api/v1/admin/security-policy/bans/unblock"
    )
}

pub(crate) fn client_network(ip: IpAddr) -> IpNet {
    let ip = ip.to_canonical();
    IpNet::new(ip, if ip.is_ipv4() { 24 } else { 48 })
        .expect("prefix is valid for its address family")
        .trunc()
}

fn application_path(path: &str) -> bool {
    [
        "/api",
        "/relay",
        "/desktop",
        "/gateway",
        "/collaboration",
        "/cloud-ssh",
        "/remote",
    ]
    .iter()
    .any(|prefix| {
        path == *prefix
            || path
                .strip_prefix(prefix)
                .is_some_and(|tail| tail.starts_with('/'))
    })
}

fn cli_grant_path(path: &str) -> bool {
    matches!(
        path,
        "/api/v1/auth/cli-device/start"
            | "/api/v1/auth/cli-device/inspect"
            | "/api/v1/auth/cli-device/approve"
            | "/api/v1/auth/cli-device/poll"
    )
}

fn tracks_failure(path: &str, method: &Method) -> bool {
    if method == Method::DELETE {
        return path == "/api/v1/auth/mfa/totp";
    }
    method == Method::POST
        && (cli_grant_path(path)
            || matches!(
                path,
                "/api/v1/auth/login"
                    | "/api/v1/auth/password-device"
                    | "/api/v1/auth/login/mfa"
                    | "/api/v1/auth/register"
                    | "/api/v1/auth/prelogin"
                    | "/api/v1/auth/password-change"
                    | "/api/v1/auth/password-reset"
                    | "/api/v1/auth/mfa/totp/setup"
                    | "/api/v1/auth/mfa/totp/confirm"
                    | "/api/v1/auth/mfa/recovery-codes"
                    | "/api/v1/auth/recovery/start"
                    | "/api/v1/auth/recovery/inspect"
                    | "/api/v1/auth/recovery/complete"
                    | "/api/v1/account/delete"
                    | "/api/v1/account/delete/cancel"
                    | "/api/v1/guest/redeem"
            ))
}

fn authentication_failed(response: &Response, guest_redemption: bool) -> bool {
    // Match domain errors, so expired access credentials on ordinary reads,
    // Axum body rejection, and normal device poll backoff do not count.
    response
        .extensions()
        .get::<ErrorCode>()
        .is_some_and(|code| {
            matches!(
                code.0.as_str(),
                "AUTH_REQUIRED"
                    | "REAUTH_REQUIRED"
                    | "INVALID_CREDENTIAL"
                    | "ACCOUNT_INVITATION_INVALID"
                    | "RECOVERY_FAILED"
                    | "DEVICE_CODE_UNAVAILABLE"
                    | "RATE_LIMITED"
            ) || (guest_redemption && code.0 == "NOT_FOUND")
        })
}

#[derive(sqlx::FromRow)]
struct TrafficPolicy {
    cli_device_login_enabled: bool,
    network_protection_enabled: bool,
    blocked_until: Option<i64>,
}

async fn effective_policy(
    state: &AppState,
    network: Option<&str>,
    now: i64,
) -> Result<TrafficPolicy, ApiError> {
    let sql = "SELECT p.cli_device_login_enabled,p.network_protection_enabled,f.blocked_until \
               FROM instance_security_policy p LEFT JOIN auth_network_failures f \
                 ON p.network_protection_enabled AND f.network=$1 AND f.blocked_until>$2 \
               WHERE p.policy_id=1";
    let query = sqlx::query_as(sql).bind(network).bind(now);
    if let Some(pool) = &state.pg_sync_pool {
        query.fetch_one(pool).await.map_err(ApiError::internal)
    } else {
        // Query types are distinct even though both databases use this SQL.
        sqlx::query_as(sql)
            .bind(network)
            .bind(now)
            .fetch_one(&state.db)
            .await
            .map_err(ApiError::internal)
    }
}

pub(crate) async fn guard(State(state): State<AppState>, request: Request, next: Next) -> Response {
    let path = request.uri().path();
    if request.method() == Method::OPTIONS || !application_path(path) || admin_path(path) {
        return next.run(request).await;
    }
    let cli_grant = request.method() == Method::POST && cli_grant_path(path);
    let track_failure = tracks_failure(path, request.method());
    let guest_redemption = path == "/api/v1/guest/redeem";
    let network = request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|ConnectInfo(peer)| {
            let ip = device_activity::client_ip(
                peer.ip(),
                request.headers(),
                &state.device_trusted_proxies,
            );
            client_network(ip).to_string()
        });
    if network.is_none() && !cli_grant {
        return next.run(request).await;
    }

    let now = Utc::now().timestamp();
    let policy = match effective_policy(&state, network.as_deref(), now).await {
        Ok(policy) => policy,
        Err(error) => return error.into_response(),
    };
    if let Some(until) = policy.blocked_until {
        return ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "NETWORK_BLOCKED",
            "authentication failures temporarily blocked this network",
        )
        .with_retry_after((until - now) as u64)
        .into_response();
    }
    if cli_grant && !policy.cli_device_login_enabled {
        return crate::cli_device_login::disabled().into_response();
    }

    let response = next.run(request).await;
    if policy.network_protection_enabled
        && track_failure
        && authentication_failed(&response, guest_redemption)
        && let Some(network) = network
        && record_failure(&state, &network, Utc::now().timestamp())
            .await
            .is_err()
    {
        // Authentication already failed. Keep its original response and keep
        // network identifiers and credentials out of operational logs.
        tracing::error!("Could not record a failed authentication attempt");
    }
    response
}

// This upsert serializes increments for each network across service nodes.
// The attempt that reaches the threshold keeps its original auth response;
// subsequent requests are rejected by the preflight check until the ban ends.
const RECORD_FAILURE: &str = "INSERT INTO auth_network_failures(network,failures,window_expires_at,blocked_until) \
     SELECT $1,1,CAST($2 AS BIGINT)+CAST($3 AS BIGINT),\
       CASE WHEN failure_threshold=1 THEN $2+ban_duration_seconds ELSE 0 END \
     FROM instance_security_policy WHERE policy_id=1 AND network_protection_enabled \
     ON CONFLICT(network) DO UPDATE SET \
       failures=CASE WHEN auth_network_failures.window_expires_at<=$2 \
                           OR auth_network_failures.blocked_until>0 THEN 1 \
                     ELSE auth_network_failures.failures+1 END, \
       window_expires_at=CASE WHEN auth_network_failures.window_expires_at<=$2 \
                                    OR auth_network_failures.blocked_until>0 THEN excluded.window_expires_at \
                              ELSE auth_network_failures.window_expires_at END, \
       blocked_until=CASE WHEN (CASE WHEN auth_network_failures.window_expires_at<=$2 \
                                          OR auth_network_failures.blocked_until>0 THEN 1 \
                                    ELSE auth_network_failures.failures+1 END) \
                               >= (SELECT failure_threshold FROM instance_security_policy WHERE policy_id=1) \
                          THEN $2+(SELECT ban_duration_seconds FROM instance_security_policy WHERE policy_id=1) \
                          ELSE 0 END \
     WHERE auth_network_failures.blocked_until<=$2";

async fn record_failure(state: &AppState, network: &str, now: i64) -> Result<(), ApiError> {
    let window = crate::security_policy::FAILURE_WINDOW_SECONDS;
    if let Some(pool) = &state.pg_sync_pool {
        sqlx::query(RECORD_FAILURE)
            .bind(network)
            .bind(now)
            .bind(window)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
    } else {
        sqlx::query(RECORD_FAILURE)
            .bind(network)
            .bind(now)
            .bind(window)
            .execute(&state.db)
            .await
            .map_err(ApiError::internal)?;
    }
    Ok(())
}

pub(crate) async fn prune(state: &AppState) -> Result<(), ApiError> {
    let sql = "DELETE FROM auth_network_failures WHERE network IN (\
                 SELECT network FROM auth_network_failures \
                 WHERE window_expires_at<=$1 AND blocked_until<=$1 \
                 ORDER BY window_expires_at LIMIT 10000)";
    let now = Utc::now().timestamp();
    if let Some(pool) = &state.pg_sync_pool {
        sqlx::query(sql)
            .bind(now)
            .execute(pool)
            .await
            .map_err(ApiError::internal)?;
    } else {
        sqlx::query(sql)
            .bind(now)
            .execute(&state.db)
            .await
            .map_err(ApiError::internal)?;
    }
    Ok(())
}
