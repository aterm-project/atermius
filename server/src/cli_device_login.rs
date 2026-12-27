use std::net::{IpAddr, SocketAddr};

use axum::{
    Json, Router,
    extract::{ConnectInfo, Path, State},
    http::{HeaderMap, StatusCode},
    routing::{delete, get, post},
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use chrono::Utc;
use hmac::{Hmac, Mac};
use rand::Rng;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::Sha256;
use tower_http::limit::RequestBodyLimitLayer;
use uuid::Uuid;

use crate::{ApiError, AppState, auth, rate_limit::AuthOperation, sha256_hex};

const POLL_INTERVAL: i64 = 5;
const SESSION_TTL: i64 = 30 * 24 * 60 * 60;
const ALPHABET: &[u8] = b"23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
const TOKEN_PREFIX: &str = "atcli_";

// SQLite and PostgreSQL share the grant schema and the queries below. Keep
// placeholders in first-use order, which is how SQLite numbers named binds.
macro_rules! db {
    ($state:expr, $query:ident $(::<$row:ty>)?, $sql:expr, $method:ident, $($arg:expr),* $(,)?) => {{
        if let Some(pool) = &$state.pg_sync_pool {
            sqlx::$query $(::<_, $row>)? ($sql) $(.bind($arg))* .$method(pool).await
                .map_err(ApiError::internal)
        } else {
            sqlx::$query $(::<_, $row>)? ($sql) $(.bind($arg))* .$method(&$state.db).await
                .map_err(ApiError::internal)
        }
    }};
}

// Both drivers expose the same count through their distinct result types.
macro_rules! write {
    ($state:expr, $sql:expr, $($arg:expr),+ $(,)?) => {{
        let result: Result<u64, ApiError> =
            if let Some(pool) = &$state.pg_sync_pool {
                sqlx::query($sql) $(.bind($arg))+ .execute(pool).await
                    .map(|result| result.rows_affected()).map_err(ApiError::internal)
            } else {
                sqlx::query($sql) $(.bind($arg))+ .execute(&$state.db).await
                    .map(|result| result.rows_affected()).map_err(ApiError::internal)
            };
        result
    }};
}

pub(crate) fn routes() -> Router<AppState> {
    Router::new()
        .route("/api/v1/auth/cli-device/start", post(start))
        .route("/api/v1/auth/cli-device/inspect", post(inspect))
        .route("/api/v1/auth/cli-device/poll", post(poll))
        .route(
            "/api/v1/auth/cli-device/session",
            get(status).delete(logout),
        )
        .route("/api/v1/auth/cli-device/sessions", get(list))
        .route("/api/v1/auth/cli-device/sessions/{id}", delete(revoke))
        .layer(RequestBodyLimitLayer::new(2048))
        .merge(
            Router::new()
                .route("/api/v1/auth/cli-device/approve", post(approve))
                .layer(RequestBodyLimitLayer::new(1024 * 1024)),
        )
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct StartRequest {
    device_name: String,
    encryption_public_key: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct UserCode {
    user_code: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Approval {
    login_id: Uuid,
    user_code: String,
    enrollment: Option<auth::AddDeviceRequest>,
    cli_bundle: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PollRequest {
    device_code: String,
}

#[derive(Serialize, sqlx::FromRow)]
struct LoginReview {
    login_id: String,
    device_name: String,
    encryption_public_key: Option<String>,
    requested_at: i64,
    expires_at: i64,
}

#[derive(Serialize, sqlx::FromRow)]
struct CliSession {
    login_id: String,
    device_name: String,
    signed_in_at: i64,
    expires_at: i64,
}

#[derive(Serialize, sqlx::FromRow)]
struct CliAccount {
    account_id: String,
    username: String,
    expires_at: i64,
}

#[derive(sqlx::FromRow)]
struct RedeemedAccount {
    account_id: String,
    username: String,
    expires_at: i64,
    cli_bundle: Option<String>,
}

fn display_code() -> String {
    let mut rng = rand::thread_rng();
    let mut code = String::with_capacity(9);
    for index in 0..8 {
        if index == 4 {
            code.push('-');
        }
        code.push(char::from(ALPHABET[rng.gen_range(0..ALPHABET.len())]));
    }
    code
}

fn user_code_hash(state: &AppState, input: &str) -> Result<String, ApiError> {
    let normalized = input.trim().to_ascii_uppercase();
    let parts = if normalized.len() == 9 && normalized.as_bytes()[4] == b'-' {
        [&normalized[..4], &normalized[5..]].concat()
    } else {
        normalized
    };
    if parts.len() != 8 || !parts.bytes().all(|ch| ALPHABET.contains(&ch)) {
        return Err(unavailable());
    }
    let mut mac =
        Hmac::<Sha256>::new_from_slice(&*state.auth_rate_key).map_err(ApiError::internal)?;
    mac.update(b"atermius/cli-device-user-code/v1\0");
    mac.update(parts.as_bytes());
    Ok(hex::encode(mac.finalize().into_bytes()))
}

fn unavailable() -> ApiError {
    ApiError::new(
        StatusCode::NOT_FOUND,
        "DEVICE_CODE_UNAVAILABLE",
        "The device code is invalid, expired, or already used.",
    )
}

pub(crate) fn disabled() -> ApiError {
    ApiError::forbidden(
        "CLI_DEVICE_LOGIN_DISABLED",
        "device-code sign-in is disabled on this instance",
    )
}

async fn device_login_enabled(state: &AppState) -> Result<bool, ApiError> {
    db!(
        state,
        query_scalar::<bool>,
        "SELECT cli_device_login_enabled FROM instance_security_policy WHERE policy_id=1",
        fetch_one,
    )
}

async fn charge(
    state: &AppState,
    operation: AuthOperation,
    subject: &str,
    peer: IpAddr,
) -> Result<(), ApiError> {
    if let Some(seconds) =
        auth::consume_auth_rate_limit(state, operation, subject, Some(peer)).await?
    {
        return Err(ApiError::rate_limited(seconds));
    }
    Ok(())
}

async fn start(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<StartRequest>,
) -> Result<Json<Value>, ApiError> {
    let name = request.device_name.trim();
    if name.is_empty() || name.len() > 100 || name.chars().any(char::is_control) {
        return Err(ApiError::bad_request(
            "INVALID_DEVICE_NAME",
            "Enter a CLI device name of 1 to 100 UTF-8 bytes.",
        ));
    }
    if let Some(key) = &request.encryption_public_key {
        if URL_SAFE_NO_PAD
            .decode(key)
            .map_or(true, |bytes| bytes.len() != 32)
        {
            return Err(ApiError::bad_request(
                "INVALID_DEVICE",
                "invalid CLI encryption key",
            ));
        }
    }
    let peer =
        crate::device_activity::client_ip(peer.ip(), &headers, &state.device_trusted_proxies);
    charge(&state, AuthOperation::CliDeviceStart, "cli", peer).await?;
    let now = Utc::now().timestamp();
    let device_code = auth::random_token();
    let device_hash = sha256_hex(device_code.as_bytes());
    // PostgreSQL holds the shared policy-row lock through the insert. A
    // concurrent disable either deletes this grant or prevents its creation.
    // SQLite serializes this writer with the policy update.
    let lock_clause = if state.pg_sync_pool.is_some() {
        " FOR SHARE"
    } else {
        ""
    };
    let sql = format!(
        "INSERT INTO cli_device_logins(login_id,generation,device_code_hash,user_code_hash,\
         device_name,requested_at,expires_at,next_poll_at,encryption_public_key) \
         SELECT $1,$2,$3,$4,$5,CAST($6 AS BIGINT),$6+device_code_ttl_seconds,$7,$8 \
         FROM instance_security_policy WHERE policy_id=1 AND cli_device_login_enabled{lock_clause} \
         ON CONFLICT(user_code_hash) DO NOTHING RETURNING expires_at"
    );
    for _ in 0..4 {
        let code = display_code();
        let expires_at = db!(
            state,
            query_scalar::<i64>,
            &sql,
            fetch_optional,
            Uuid::new_v4().to_string(),
            &state.instance.generation,
            &device_hash,
            user_code_hash(&state, &code)?,
            name,
            now,
            now + POLL_INTERVAL,
            request.encryption_public_key.as_deref(),
        )?;
        if let Some(expires_at) = expires_at {
            let verification_path = "/settings/device-login";
            let verification_uri = state
                .config
                .public_origin
                .as_deref()
                .and_then(|origin| url::Url::parse(origin).ok())
                .and_then(|origin| origin.join(verification_path).ok())
                .map_or_else(|| verification_path.to_owned(), |uri| uri.to_string());
            return Ok(Json(json!({
                "device_code": device_code,
                "user_code": code,
                "verification_uri": verification_uri,
                "expires_in": expires_at - now,
                "interval": POLL_INTERVAL,
            })));
        }
        if !device_login_enabled(&state).await? {
            return Err(disabled());
        }
    }
    Err(ApiError::internal("could not allocate CLI device code"))
}

async fn inspect(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<UserCode>,
) -> Result<Json<LoginReview>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let peer =
        crate::device_activity::client_ip(peer.ip(), &headers, &state.device_trusted_proxies);
    charge(&state, AuthOperation::CliDeviceReview, &user.user_id, peer).await?;
    crate::business::access::require(&state,&user.user_id,crate::business::access::BASIC).await?;
    let review = db!(
        state,
        query_as::<LoginReview>,
        "SELECT login_id,device_name,encryption_public_key,requested_at,expires_at FROM cli_device_logins \
         WHERE user_code_hash=$1 AND generation=$2 AND expires_at>$3 AND user_id IS NULL",
        fetch_optional,
        user_code_hash(&state, &request.user_code)?,
        &state.instance.generation,
        Utc::now().timestamp(),
    )?
    .ok_or_else(unavailable)?;
    Ok(Json(review))
}

async fn approve(
    State(state): State<AppState>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(request): Json<Approval>,
) -> Result<StatusCode, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let peer =
        crate::device_activity::client_ip(peer.ip(), &headers, &state.device_trusted_proxies);
    charge(&state, AuthOperation::CliDeviceReview, &user.user_id, peer).await?;
    crate::business::access::require(&state,&user.user_id,crate::business::access::BASIC).await?;
    if request.enrollment.is_some() || request.cli_bundle.is_some() {
        approve_device_access(&state, &user, &request).await?;
        return Ok(StatusCode::NO_CONTENT);
    }
    let access_unexpired = if state.pg_sync_pool.is_some() {
        "s.access_expires_at>clock_timestamp()"
    } else {
        "julianday(s.access_expires_at)>julianday('now')"
    };
    let sql = format!(
        "UPDATE cli_device_logins SET user_id=$1,approver_device_id=$2,approver_session_id=$3,\
         credential_version=(SELECT credential_version FROM auth_credentials WHERE user_id=$1),\
         user_code_hash=NULL WHERE login_id=$4 AND user_code_hash=$5 AND generation=$6 \
         AND expires_at>$7 AND user_id IS NULL AND encryption_public_key IS NULL AND EXISTS (\
           SELECT 1 FROM sessions s JOIN users u ON u.user_id=s.user_id \
           JOIN devices d ON d.device_id=s.device_id AND d.user_id=s.user_id \
           WHERE s.session_id=$3 AND s.user_id=$1 AND s.device_id=$2 AND s.access_hash=$8 \
             AND s.revoked_at IS NULL AND {access_unexpired} AND u.status='active' AND d.status='active')"
    );
    let count = write!(
        state,
        &sql,
        &user.user_id,
        &user.device_id,
        &user.session_id,
        request.login_id.to_string(),
        user_code_hash(&state, &request.user_code)?,
        &state.instance.generation,
        Utc::now().timestamp(),
        &user.access_hash,
    )?;
    if count != 1 {
        return Err(unavailable());
    }
    Ok(StatusCode::NO_CONTENT)
}

async fn approve_device_access(
    state: &AppState,
    user: &auth::AuthUser,
    request: &Approval,
) -> Result<(), ApiError> {
    let enrollment = request.enrollment.as_ref().ok_or_else(unavailable)?;
    let bundle = request.cli_bundle.as_ref().ok_or_else(unavailable)?;
    if bundle.len() > 768 * 1024
        || URL_SAFE_NO_PAD
            .decode(bundle)
            .map_or(true, |bytes| bytes.len() < 48)
    {
        return Err(ApiError::invalid_envelope(
            "invalid encrypted CLI access bundle",
        ));
    }
    let id = request.login_id.to_string();
    let code_hash = user_code_hash(state, &request.user_code)?;
    let now = Utc::now().timestamp();
    let select = "SELECT device_name FROM cli_device_logins WHERE login_id=$1 \
                  AND user_code_hash=$2 AND generation=$3 AND expires_at>$4 \
                  AND user_id IS NULL AND encryption_public_key IS NOT NULL";
    let update = "UPDATE cli_device_logins SET user_id=$1,approver_device_id=$2,approver_session_id=$3, \
                  credential_version=(SELECT credential_version FROM auth_credentials WHERE user_id=$1), \
                  cli_device_id=$4,cli_bundle=$5,user_code_hash=NULL WHERE login_id=$6";
    if let Some(pool) = &state.pg_sync_pool {
        let mut tx = pool.begin().await.map_err(ApiError::internal)?;
        crate::pg_sync_auth::PgSyncAuthRepository::recheck_active_principal_for_sync_tx(
            &mut tx, user,
        )
        .await?;
        let name: String = sqlx::query_scalar(&format!("{select} FOR UPDATE"))
            .bind(&id)
            .bind(&code_hash)
            .bind(&state.instance.generation)
            .bind(now)
            .fetch_optional(&mut *tx)
            .await
            .map_err(ApiError::internal)?
            .ok_or_else(unavailable)?;
        if name != enrollment.device.name {
            return Err(unavailable());
        }
        crate::pg_device_enrollment::PgDeviceEnrollmentRepository::new(
            pool.clone(),
            *state.auth_rate_key,
        )
        .register_device_tx(user, enrollment, &mut tx)
        .await?;
        sqlx::query(update)
            .bind(&user.user_id)
            .bind(&user.device_id)
            .bind(&user.session_id)
            .bind(&enrollment.device.device_id)
            .bind(bundle)
            .bind(&id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        tx.commit().await.map_err(ApiError::internal)?;
    } else {
        let mut tx = state
            .db
            .begin_with("BEGIN IMMEDIATE")
            .await
            .map_err(ApiError::internal)?;
        crate::require_active_session_device_tx(&mut tx, user).await?;
        if crate::business::access::enabled(state) {
            crate::business::access::get(&mut tx,&user.user_id).await?.require(crate::business::access::BASIC)?;
        }
        let name: String = sqlx::query_scalar(select)
            .bind(&id)
            .bind(&code_hash)
            .bind(&state.instance.generation)
            .bind(now)
            .fetch_optional(&mut *tx)
            .await
            .map_err(ApiError::internal)?
            .ok_or_else(unavailable)?;
        if name != enrollment.device.name {
            return Err(unavailable());
        }
        auth::register_device_tx(state, user, enrollment, &mut tx).await?;
        sqlx::query(update)
            .bind(&user.user_id)
            .bind(&user.device_id)
            .bind(&user.session_id)
            .bind(&enrollment.device.device_id)
            .bind(bundle)
            .bind(&id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        tx.commit().await.map_err(ApiError::internal)?;
    }
    Ok(())
}

async fn poll(
    State(state): State<AppState>,
    Json(request): Json<PollRequest>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    let device_hash = sha256_hex(
        valid_secret(&request.device_code)
            .ok_or_else(unavailable)?
            .as_bytes(),
    );
    let now = Utc::now().timestamp();
    let generation = &state.instance.generation;
    let reservation = db!(
        state,
        query_scalar::<Option<String>>,
        "UPDATE cli_device_logins SET next_poll_at=$1 WHERE device_code_hash=$2 \
         AND generation=$3 AND expires_at>$4 AND next_poll_at<=$4 RETURNING user_id",
        fetch_optional,
        now + POLL_INTERVAL,
        &device_hash,
        generation,
        now,
    )?;
    let Some(approved) = reservation else {
        let next_poll = db!(
            state,
            query_scalar::<i64>,
            "SELECT next_poll_at FROM cli_device_logins \
             WHERE device_code_hash=$1 AND generation=$2 AND expires_at>$3",
            fetch_optional,
            &device_hash,
            generation,
            now,
        )?
        .ok_or_else(unavailable)?;
        let mut error = ApiError::new(
            StatusCode::TOO_MANY_REQUESTS,
            "DEVICE_LOGIN_SLOW_DOWN",
            "Wait before checking device login again.",
        );
        error.retry_after_secs = Some((next_poll - now).max(1) as u64);
        return Err(error);
    };
    if approved.is_none() {
        return Ok((StatusCode::ACCEPTED, Json(json!({"status": "pending"}))));
    }

    if let Some(uid)=approved.as_deref(){
        crate::business::access::require(&state,uid,crate::business::access::BASIC).await?;
    }
    let token = format!("{TOKEN_PREFIX}{}", auth::random_token());
    let now = Utc::now().timestamp();
    let account = db!(
        state, query_as::<RedeemedAccount>,
        "UPDATE cli_device_logins SET token_hash=$1, signed_in_at=$2, expires_at=$3, \
         device_code_hash=NULL, approver_session_id=NULL \
         WHERE device_code_hash=$4 AND generation=$5 AND expires_at>$2 AND EXISTS (\
           SELECT 1 FROM users u JOIN auth_credentials c ON c.user_id=u.user_id \
           JOIN devices d ON d.user_id=u.user_id \
           JOIN sessions s ON s.device_id=d.device_id AND s.user_id=u.user_id \
           WHERE u.user_id=cli_device_logins.user_id AND u.status='active' \
             AND d.device_id=cli_device_logins.approver_device_id AND d.status='active' \
             AND s.session_id=cli_device_logins.approver_session_id AND s.revoked_at IS NULL \
             AND c.credential_version=cli_device_logins.credential_version) \
         RETURNING user_id AS account_id, expires_at, cli_bundle, \
                   (SELECT u.username FROM users u WHERE u.user_id=cli_device_logins.user_id) AS username",
        fetch_optional, sha256_hex(token.as_bytes()), now, now + SESSION_TTL,
        &device_hash, generation,
    )?.ok_or_else(unavailable)?;

    Ok((
        StatusCode::OK,
        Json(json!({
            "access_token": token,
            "account_id": account.account_id,
            "username": account.username,
            "expires_at": account.expires_at,
            "cli_bundle": account.cli_bundle,
        })),
    ))
}

fn valid_secret(value: &str) -> Option<&str> {
    (value.len() == 43
        && value
            .bytes()
            .all(|ch| ch.is_ascii_alphanumeric() || ch == b'-' || ch == b'_'))
    .then_some(value)
}

fn cli_token_hash(headers: &HeaderMap) -> Result<String, ApiError> {
    let token = auth::bearer_token(headers)?;
    token
        .strip_prefix(TOKEN_PREFIX)
        .and_then(valid_secret)
        .ok_or_else(ApiError::unauthorized)?;
    Ok(sha256_hex(token.as_bytes()))
}

const ACTIVE_CLI_SESSIONS: &str = "FROM cli_device_logins l JOIN users u ON u.user_id=l.user_id \
     JOIN auth_credentials c ON c.user_id=l.user_id AND c.credential_version=l.credential_version \
     JOIN devices d ON d.device_id=l.approver_device_id AND d.user_id=l.user_id \
     WHERE u.status='active' AND d.status='active' AND l.token_hash IS NOT NULL \
     AND (l.cli_device_id IS NULL OR EXISTS(SELECT 1 FROM sessions s JOIN devices cd \
       ON cd.device_id=s.device_id AND cd.user_id=s.user_id \
       WHERE s.session_id=l.login_id AND s.access_hash=l.token_hash AND s.revoked_at IS NULL \
       AND cd.status='active'))";

async fn status(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<CliAccount>, ApiError> {
    let sql = format!(
        "SELECT l.user_id AS account_id,u.username,l.expires_at {ACTIVE_CLI_SESSIONS} \
         AND l.token_hash=$1 AND l.generation=$2 AND l.expires_at>$3"
    );
    let account = db!(
        state,
        query_as::<CliAccount>,
        &sql,
        fetch_optional,
        cli_token_hash(&headers)?,
        &state.instance.generation,
        Utc::now().timestamp(),
    )?
    .ok_or_else(ApiError::unauthorized)?;
    crate::business::access::require(&state,&account.account_id,crate::business::access::BASIC).await?;
    Ok(Json(account))
}

async fn logout(State(state): State<AppState>, headers: HeaderMap) -> Result<StatusCode, ApiError> {
    write!(
        state,
        "DELETE FROM cli_device_logins WHERE token_hash=$1",
        cli_token_hash(&headers)?,
    )?;
    Ok(StatusCode::NO_CONTENT)
}

async fn list(State(state): State<AppState>, headers: HeaderMap) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let sql = format!(
        "SELECT l.login_id,l.device_name,l.signed_in_at,l.expires_at {ACTIVE_CLI_SESSIONS} \
         AND l.user_id=$1 AND l.generation=$2 AND l.expires_at>$3 \
         ORDER BY l.signed_in_at DESC,l.login_id"
    );
    let sessions = db!(
        state,
        query_as::<CliSession>,
        &sql,
        fetch_all,
        &user.user_id,
        &state.instance.generation,
        Utc::now().timestamp(),
    )?;
    Ok(Json(json!({
        "sessions": sessions,
        "device_code_login_enabled": device_login_enabled(&state).await?,
    })))
}

async fn revoke(
    State(state): State<AppState>,
    Path(login_id): Path<Uuid>,
    headers: HeaderMap,
) -> Result<StatusCode, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let count = write!(
        state,
        "DELETE FROM cli_device_logins WHERE login_id=$1 AND user_id=$2 AND token_hash IS NOT NULL",
        login_id.to_string(),
        user.user_id,
    )?;
    if count == 0 {
        return Err(ApiError::not_found());
    }
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn prune(state: &AppState) -> Result<(), ApiError> {
    write!(
        state,
        "DELETE FROM cli_device_logins WHERE login_id IN (\
          SELECT login_id FROM cli_device_logins WHERE expires_at<=$1 ORDER BY expires_at LIMIT 10000)",
        Utc::now().timestamp(),
    )?;
    Ok(())
}
