//! Instance roles (root, admin, auditor) and the one place that decides what
//! each of them may do.
//!
//! Root comes from `ATERMIUS_ADMIN_USERNAMES`. Admins and auditors are stored
//! and work only while their account has two-step sign-in enabled. Every admin
//! route that does not ask for a capability here stays root only through
//! `require_instance_admin_{read,write}_tx`. No role gives access to Vault
//! keys or content. Stored roles exist on the SQLite runtime only.
use std::net::SocketAddr;

use axum::{
    Extension, Json, Router,
    extract::{ConnectInfo, Path, State},
    http::{HeaderMap, StatusCode},
    routing::{get, put},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{QueryBuilder, Row, Sqlite, SqliteConnection, Transaction};

use crate::{ApiError, AppState, auth};

#[cfg(test)]
#[path = "instance_roles_tests.rs"]
mod tests;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum InstanceCapability {
    OverviewRead,
    AccountsRead,
    AccountsWrite,
    OrganizationsRead,
    OrganizationsWrite,
    VaultsRead,
    VaultsQuota,
    AuditRead,
    RolesWrite,
}

impl InstanceCapability {
    const ALL: [Self; 9] = [
        Self::OverviewRead,
        Self::AccountsRead,
        Self::AccountsWrite,
        Self::OrganizationsRead,
        Self::OrganizationsWrite,
        Self::VaultsRead,
        Self::VaultsQuota,
        Self::AuditRead,
        Self::RolesWrite,
    ];

    fn wire_name(self) -> &'static str {
        match self {
            Self::OverviewRead => "overview.read",
            Self::AccountsRead => "accounts.read",
            Self::AccountsWrite => "accounts.write",
            Self::OrganizationsRead => "organizations.read",
            Self::OrganizationsWrite => "organizations.write",
            Self::VaultsRead => "vaults.read",
            Self::VaultsQuota => "vaults.quota",
            Self::AuditRead => "audit.read",
            Self::RolesWrite => "roles.write",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum InstanceRole {
    Root,
    Admin,
    Auditor,
}

impl InstanceRole {
    pub(crate) fn wire_name(self) -> &'static str {
        match self {
            Self::Root => "root",
            Self::Admin => "admin",
            Self::Auditor => "auditor",
        }
    }

    fn allows(self, capability: InstanceCapability) -> bool {
        use InstanceCapability as C;
        match self {
            Self::Root => true,
            Self::Admin => capability != C::RolesWrite,
            Self::Auditor => matches!(
                capability,
                C::OverviewRead | C::AccountsRead | C::OrganizationsRead | C::VaultsRead | C::AuditRead
            ),
        }
    }
}

/// The role an account holds, and whether it has two-step sign-in enabled.
async fn assigned_role(
    conn: &mut SqliteConnection,
    state: &AppState,
    user_id: &str,
) -> Result<Option<(InstanceRole, bool)>, ApiError> {
    let row = sqlx::query(
        "SELECT u.username,r.role,EXISTS(SELECT 1 FROM auth_mfa m WHERE m.user_id=u.user_id AND m.enabled_at IS NOT NULL AND m.totp_seed_envelope IS NOT NULL) AS mfa \
         FROM users u LEFT JOIN instance_roles r ON r.user_id=u.user_id WHERE u.user_id=?",
    )
    .bind(user_id)
    .fetch_optional(&mut *conn)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(ApiError::unauthorized)?;
    let mfa: bool = row.get("mfa");
    if state.config.is_instance_admin(&row.get::<String, _>("username")) {
        return Ok(Some((InstanceRole::Root, mfa)));
    }
    Ok(match row.get::<Option<String>, _>("role").as_deref() {
        Some("admin") => Some((InstanceRole::Admin, mfa)),
        Some("auditor") => Some((InstanceRole::Auditor, mfa)),
        _ => None,
    })
}

fn decide(assigned: Option<(InstanceRole, bool)>, capability: InstanceCapability) -> Result<InstanceRole, ApiError> {
    match assigned {
        Some((role, mfa)) if role.allows(capability) => {
            if role == InstanceRole::Root || mfa {
                Ok(role)
            } else {
                Err(ApiError::forbidden(
                    "INSTANCE_ADMIN_MFA_REQUIRED",
                    "enable two-step sign-in to use this instance role",
                ))
            }
        }
        _ => Err(ApiError::forbidden(
            "INSTANCE_ADMIN_REQUIRED",
            "this account is not configured for instance administration",
        )),
    }
}

pub(crate) async fn require_instance_capability_read_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    user: &auth::AuthUser,
    capability: InstanceCapability,
) -> Result<InstanceRole, ApiError> {
    crate::require_active_session_device_read_tx(tx, user).await?;
    decide(assigned_role(tx, state, &user.user_id).await?, capability)
}

pub(crate) async fn require_instance_capability_write_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    user: &auth::AuthUser,
    capability: InstanceCapability,
) -> Result<InstanceRole, ApiError> {
    crate::require_active_session_device_tx(tx, user).await?;
    decide(assigned_role(tx, state, &user.user_id).await?, capability)
}

/// Refuses early, before any writer or password work. The transaction checks
/// again.
pub(crate) async fn precheck_instance_capability(
    state: &AppState,
    user_id: &str,
    capability: InstanceCapability,
) -> Result<InstanceRole, ApiError> {
    let mut conn = state.db.acquire().await.map_err(ApiError::internal)?;
    check_capability(&mut conn, state, user_id, capability).await
}

pub(crate) async fn check_capability(
    conn: &mut SqliteConnection,
    state: &AppState,
    user_id: &str,
    capability: InstanceCapability,
) -> Result<InstanceRole, ApiError> {
    decide(assigned_role(conn, state, user_id).await?, capability)
}

/// The role that is in effect now: a stored role without two-step sign-in is none.
pub(crate) async fn effective_role(state: &AppState, user_id: &str) -> Result<Option<InstanceRole>, ApiError> {
    let mut conn = state.db.acquire().await.map_err(ApiError::internal)?;
    Ok(assigned_role(&mut conn, state, user_id)
        .await?
        .and_then(|(role, mfa)| (role == InstanceRole::Root || mfa).then_some(role)))
}

fn policy_json(role: Option<InstanceRole>, blocked: bool) -> Vec<(&'static str, Value)> {
    let mut capabilities: Vec<&'static str> = match role {
        Some(role) => InstanceCapability::ALL
            .into_iter()
            .filter(|capability| role.allows(*capability))
            .map(InstanceCapability::wire_name)
            .collect(),
        None => Vec::new(),
    };
    if role == Some(InstanceRole::Root) {
        capabilities.push("root");
    }
    capabilities.sort_unstable();
    let mut fields = vec![
        ("instance_role", json!(role.map(InstanceRole::wire_name))),
        ("instance_capabilities", json!(capabilities)),
    ];
    if blocked {
        fields.push(("instance_role_blocked", json!("mfa")));
    }
    fields
}

/// Adds the role fields of `GET /me` to the policy object.
pub(crate) async fn add_me_policy(state: &AppState, user_id: &str, policy: &mut Value) -> Result<(), ApiError> {
    let mut conn = state.db.acquire().await.map_err(ApiError::internal)?;
    let assigned = assigned_role(&mut conn, state, user_id).await?;
    let role = assigned.and_then(|(role, mfa)| (role == InstanceRole::Root || mfa).then_some(role));
    for (key, value) in policy_json(role, assigned.is_some() && role.is_none()) {
        policy[key] = value;
    }
    Ok(())
}

/// The same fields on runtimes without stored roles.
pub(crate) fn add_root_only_policy(is_root: bool, policy: &mut Value) {
    for (key, value) in policy_json(is_root.then_some(InstanceRole::Root), false) {
        policy[key] = value;
    }
}

// ---------------------------------------------------------------------------
// Protected accounts and password re-entry
// ---------------------------------------------------------------------------

/// Only root may act on an account that is root or holds a stored role.
pub(crate) async fn require_unprotected_target_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    actor: InstanceRole,
    target_user_id: &str,
) -> Result<(), ApiError> {
    if actor == InstanceRole::Root {
        return Ok(());
    }
    let target: Option<(String, bool)> = sqlx::query_as(
        "SELECT u.username,EXISTS(SELECT 1 FROM instance_roles r WHERE r.user_id=u.user_id) FROM users u WHERE u.user_id=?",
    )
    .bind(target_user_id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    match target {
        Some((username, stored)) if stored || state.config.is_instance_admin(&username) => Err(role_protected()),
        _ => Ok(()),
    }
}

pub(crate) fn role_protected() -> ApiError {
    ApiError::forbidden(
        "INSTANCE_ROLE_PROTECTED",
        "only a root administrator can change an account that has an instance role",
    )
}

/// A password that was entered again and checked, if one was sent.
pub(crate) struct StepUp(Option<String>);

/// Checks a sent `login_verifier` against its own rate limit, so it never uses
/// up sign-in attempts. A wrong one is always 401 `REAUTH_REQUIRED`.
pub(crate) async fn step_up(
    state: &AppState,
    user: &auth::AuthUser,
    verifier: Option<&str>,
    peer: Option<SocketAddr>,
) -> Result<StepUp, ApiError> {
    Ok(StepUp(match verifier {
        Some(verifier) => Some(crate::account::verify_step_up(state, crate::rate_limit::AuthOperation::StepUp, &user.user_id, verifier, peer).await?),
        None => None,
    }))
}

impl StepUp {
    /// Inside the write transaction: the password must not have changed since
    /// it was checked, and must have been sent when `required`.
    pub(crate) async fn confirm_tx(
        &self,
        tx: &mut Transaction<'_, Sqlite>,
        user_id: &str,
        required: bool,
    ) -> Result<(), ApiError> {
        let Some(verified) = self.0.as_deref() else {
            return if required { Err(ApiError::reauth_required()) } else { Ok(()) };
        };
        let current: Option<String> =
            sqlx::query_scalar("SELECT login_verifier_hash FROM auth_credentials WHERE user_id=?")
                .bind(user_id)
                .fetch_optional(&mut **tx)
                .await
                .map_err(ApiError::internal)?;
        if current.as_deref() == Some(verified) {
            Ok(())
        } else {
            Err(ApiError::reauth_required())
        }
    }

    /// The rule of the older destructive routes: optional for root (older
    /// clients), required for a stored admin.
    pub(crate) async fn confirm_unless_root_tx(
        &self,
        tx: &mut Transaction<'_, Sqlite>,
        user_id: &str,
        actor: InstanceRole,
    ) -> Result<(), ApiError> {
        self.confirm_tx(tx, user_id, actor != InstanceRole::Root).await
    }
}

// ---------------------------------------------------------------------------
// Routes
// ---------------------------------------------------------------------------

pub(crate) fn routes() -> Router<AppState> {
    Router::new()
        .route("/api/v1/admin/roles", get(list_roles))
        .route("/api/v1/admin/roles/{user_id}", put(set_role).delete(remove_role))
        .route(
            "/api/v1/admin/accounts/{user_id}/offboarding",
            get(crate::cloud_orgs_admin::account_offboarding),
        )
}

fn require_sqlite(state: &AppState) -> Result<(), ApiError> {
    if state.pg_sync_pool.is_some() {
        Err(ApiError::new(
            StatusCode::SERVICE_UNAVAILABLE,
            "INSTANCE_ROLES_UNAVAILABLE",
            "instance roles are not available on this server",
        ))
    } else {
        Ok(())
    }
}

async fn role_entries_tx(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    only: Option<&str>,
) -> Result<Vec<Value>, ApiError> {
    let mut query: QueryBuilder<Sqlite> = QueryBuilder::new(
        "SELECT u.user_id,u.username,u.status,r.role,r.granted_at,g.username AS granted_by,\
         EXISTS(SELECT 1 FROM auth_mfa m WHERE m.user_id=u.user_id AND m.enabled_at IS NOT NULL AND m.totp_seed_envelope IS NOT NULL) AS mfa \
         FROM users u LEFT JOIN instance_roles r ON r.user_id=u.user_id LEFT JOIN users g ON g.user_id=r.granted_by \
         WHERE (r.user_id IS NOT NULL",
    );
    if !state.config.admin_usernames.is_empty() {
        query.push(" OR u.username IN (");
        let mut separated = query.separated(",");
        for username in &state.config.admin_usernames {
            separated.push_bind(username);
        }
        query.push(")");
    }
    query.push(")");
    if let Some(user_id) = only {
        query.push(" AND u.user_id=").push_bind(user_id.to_owned());
    }
    query.push(" ORDER BY u.username");
    let rows = query.build().fetch_all(&mut **tx).await.map_err(ApiError::internal)?;
    let mut entries: Vec<(u8, Value)> = rows
        .iter()
        .map(|row| {
            let username: String = row.get("username");
            let root = state.config.is_instance_admin(&username);
            let role = if root { "root".to_owned() } else { row.get::<Option<String>, _>("role").unwrap_or_default() };
            let rank = match role.as_str() {
                "root" => 0,
                "admin" => 1,
                _ => 2,
            };
            (
                rank,
                json!({
                    "user_id": row.get::<String, _>("user_id"),
                    "username": username,
                    "role": role,
                    "status": row.get::<String, _>("status"),
                    "mfa_enabled": row.get::<bool, _>("mfa"),
                    "granted_by_username": if root { None } else { row.get::<Option<String>, _>("granted_by") },
                    "granted_at": if root { None } else { row.get::<Option<String>, _>("granted_at") },
                }),
            )
        })
        .collect();
    entries.sort_by_key(|(rank, _)| *rank);
    Ok(entries.into_iter().map(|(_, entry)| entry).collect())
}

async fn list_roles(State(state): State<AppState>, headers: HeaderMap) -> Result<Json<Value>, ApiError> {
    require_sqlite(&state)?;
    let user = auth::authenticate(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, InstanceCapability::OverviewRead).await?;
    let roles = role_entries_tx(&mut tx, &state, None).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "roles": roles,
        // Without the server's key nobody can set two-step sign-in up, and a
        // stored role never takes effect.
        "two_step_available": state.mfa_encryption_key.is_some(),
    })))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SetRoleRequest {
    role: StoredRole,
    #[serde(default)]
    login_verifier: Option<String>,
}

#[derive(Deserialize, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum StoredRole {
    Admin,
    Auditor,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RemoveRoleRequest {
    #[serde(default)]
    login_verifier: Option<String>,
}

type Peer = Option<Extension<ConnectInfo<SocketAddr>>>;

pub(crate) fn peer_address(peer: Option<Extension<ConnectInfo<SocketAddr>>>) -> Option<SocketAddr> {
    peer.map(|Extension(ConnectInfo(address))| address)
}

/// The writer transaction of a role change: root, with the password again, on
/// an existing account.
async fn role_change_tx<'a>(
    state: &'a AppState,
    headers: &HeaderMap,
    peer: Peer,
    verifier: Option<&str>,
    target_id: &str,
) -> Result<(Transaction<'a, Sqlite>, auth::AuthUser, String, String), ApiError> {
    require_sqlite(state)?;
    let user = auth::authenticate(state, headers).await?;
    if !crate::is_canonical_uuid(target_id) {
        return Err(ApiError::not_found());
    }
    precheck_instance_capability(state, &user.user_id, InstanceCapability::RolesWrite).await?;
    let step = step_up(state, &user, verifier, peer_address(peer)).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_write_tx(&mut tx, state, &user, InstanceCapability::RolesWrite).await?;
    step.confirm_tx(&mut tx, &user.user_id, true).await?;
    let (username, status): (String, String) =
        sqlx::query_as("SELECT username,status FROM users WHERE user_id=?")
            .bind(target_id)
            .fetch_optional(&mut *tx)
            .await
            .map_err(ApiError::internal)?
            .ok_or_else(ApiError::not_found)?;
    Ok((tx, user, username, status))
}

fn root_has_no_stored_role() -> ApiError {
    ApiError::conflict(
        "INSTANCE_ROLE_ROOT",
        "root administrators are configured on the server and cannot be given or lose a role here",
    )
}

async fn set_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Peer,
    Path(target_id): Path<String>,
    Json(request): Json<SetRoleRequest>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, username, status) =
        role_change_tx(&state, &headers, peer, request.login_verifier.as_deref(), &target_id).await?;
    if state.config.is_instance_admin(&username) {
        return Err(root_has_no_stored_role());
    }
    if status == "deleting" {
        return Err(ApiError::conflict("ACCOUNT_DELETING", "this account is being deleted"));
    }
    let role = match request.role {
        StoredRole::Admin => "admin",
        StoredRole::Auditor => "auditor",
    };
    sqlx::query(
        "INSERT INTO instance_roles(user_id,role,granted_by,granted_at) VALUES(?,?,?,?) \
         ON CONFLICT(user_id) DO UPDATE SET role=excluded.role,granted_by=excluded.granted_by,granted_at=excluded.granted_at \
         WHERE instance_roles.role<>excluded.role",
    )
    .bind(&target_id)
    .bind(role)
    .bind(&user.user_id)
    .bind(crate::now_rfc3339())
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    audit_role(&mut tx, &state, &user, "instance.role_set", &target_id).await?;
    let entry = role_entries_tx(&mut tx, &state, Some(&target_id)).await?.pop().unwrap_or(Value::Null);
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(entry))
}

async fn remove_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Peer,
    Path(target_id): Path<String>,
    Json(request): Json<RemoveRoleRequest>,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, user, username, _) =
        role_change_tx(&state, &headers, peer, request.login_verifier.as_deref(), &target_id).await?;
    let removed = sqlx::query("DELETE FROM instance_roles WHERE user_id=?")
        .bind(&target_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?
        .rows_affected()
        == 1;
    if removed {
        audit_role(&mut tx, &state, &user, "instance.role_removed", &target_id).await?;
    } else if state.config.is_instance_admin(&username) {
        return Err(root_has_no_stored_role());
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"user_id": target_id, "removed": removed})))
}

async fn audit_role(
    tx: &mut Transaction<'_, Sqlite>,
    state: &AppState,
    user: &auth::AuthUser,
    action: &str,
    target_id: &str,
) -> Result<(), ApiError> {
    crate::audit::record_instance_admin_event_tx(
        tx,
        state,
        &user.user_id,
        &user.device_id,
        action,
        "account",
        Some(target_id),
        chrono::Utc::now().timestamp(),
    )
    .await
}
