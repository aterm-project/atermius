//! Organizations, teams, organization invitations, desired Vault grants and
//! owner-consented key distribution.
//!
//! Organization data is server-visible control metadata. A grant only states
//! *desired* membership. The Vault key reaches a grantee exclusively through
//! the existing device-targeted Vault invitation, which the key-holding
//! Vault owner's client creates after confirming the recipient device
//! fingerprint; the invitation token is then sealed to that device.
use axum::{
    Extension, Json, Router,
    extract::{ConnectInfo, Path, Query, State},
    http::{HeaderMap, StatusCode},
    routing::{get, post, put},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, Transaction};
use unicode_normalization::UnicodeNormalization;

use crate::{ApiError, AppState, auth::AuthUser, cloud};

pub(crate) const MAX_ORGS_PER_USER: i64 = 50;
pub(crate) const MAX_ORG_MEMBERS: i64 = 1000;
pub(crate) const MAX_TEAMS_PER_ORG: i64 = 200;
const DEFAULT_INVITATION_SECONDS: i64 = 7 * 24 * 60 * 60;
const MAX_INVITATION_SECONDS: i64 = 14 * 24 * 60 * 60;
const MAX_SEALED_TOKEN_CHARS: usize = 256;

pub(crate) fn routes() -> Router<AppState> {
    Router::new()
        .route("/api/v1/orgs", get(list_orgs).post(create_org))
        .route(
            "/api/v1/orgs/{org_id}",
            get(get_org).put(rename_org).delete(delete_org),
        )
        .route(
            "/api/v1/orgs/{org_id}/members/{user_id}",
            put(set_member_role).delete(remove_member),
        )
        .route(
            "/api/v1/orgs/{org_id}/invitations",
            get(list_invitations).post(create_invitation),
        )
        .route(
            "/api/v1/orgs/{org_id}/invitations/{invitation_id}/revoke",
            post(revoke_invitation),
        )
        .route("/api/v1/org-invitations/inspect", post(inspect_invitation))
        .route("/api/v1/org-invitations/accept", post(accept_invitation))
        .route("/api/v1/orgs/{org_id}/audit", get(org_audit))
        .route("/api/v1/orgs/{org_id}/todo", get(org_todo))
        .route(
            "/api/v1/orgs/{org_id}/members/{user_id}/offboarding",
            get(member_offboarding),
        )
        .route("/api/v1/orgs/{org_id}/teams", post(create_team))
        .route(
            "/api/v1/orgs/{org_id}/teams/{team_id}",
            put(rename_team).delete(delete_team),
        )
        .route(
            "/api/v1/orgs/{org_id}/teams/{team_id}/members",
            put(replace_team_members),
        )
        .route(
            "/api/v1/vaults/{vault_id}/organization",
            put(attach_vault).delete(detach_vault),
        )
        .route("/api/v1/vaults/{vault_id}/grants", get(list_grants))
        .route(
            "/api/v1/vaults/{vault_id}/grants/{principal_type}/{principal_id}",
            put(set_grant).delete(remove_grant),
        )
        .route(
            "/api/v1/vaults/{vault_id}/key-distribution",
            get(key_distribution),
        )
        .route("/api/v1/vaults/{vault_id}/key-deliveries", post(create_delivery))
        .route(
            "/api/v1/vaults/{vault_id}/member-sources/{user_id}/make-direct",
            post(make_direct),
        )
        .route("/api/v1/cloud/device-card", put(publish_device_card))
        .route("/api/v1/cloud/key-deliveries", get(my_deliveries))
        .route("/api/v1/cloud/key-status", get(key_status))
        .route(
            "/api/v1/admin/organizations",
            get(crate::cloud_orgs_admin::list_organizations),
        )
        .route(
            "/api/v1/admin/organizations/{org_id}",
            get(crate::cloud_orgs_admin::get_organization),
        )
        .route(
            "/api/v1/admin/organizations/{org_id}/members/{user_id}",
            put(crate::cloud_orgs_admin::add_organization_member)
                .delete(crate::cloud_orgs_admin::remove_organization_member),
        )
        .route(
            "/api/v1/admin/organizations/{org_id}/invitations",
            post(admin_create_invitation),
        )
        .route(
            "/api/v1/admin/organizations/{org_id}/owner",
            put(crate::cloud_orgs_admin::set_organization_owner),
        )
        .route(
            "/api/v1/cloud/key-deliveries/{delivery_id}/opened",
            post(mark_delivery_opened),
        )
}

pub(crate) fn require_ready(state: &AppState) -> Result<(), ApiError> {
    if cloud::organizations_ready(state) {
        Ok(())
    } else {
        Err(cloud::organizations_disabled())
    }
}

fn org_role_required() -> ApiError {
    ApiError::forbidden("ORG_ROLE_REQUIRED", "organization owner or admin role is required")
}

pub(crate) fn invalid(message: &str) -> ApiError {
    ApiError::new(StatusCode::UNPROCESSABLE_ENTITY, "ORG_REQUEST_INVALID", message)
}

fn normalize_name(raw: &str) -> Result<(String, String), ApiError> {
    let name = raw.nfkc().collect::<String>().trim().to_owned();
    if name.is_empty() || name.chars().count() > 80 || name.chars().any(char::is_control) {
        return Err(invalid("names must be 1–80 printable characters"));
    }
    let key = name.to_lowercase();
    Ok((name, key))
}

/// Opens a writer transaction bound to the caller's live session.
async fn write_tx<'a>(state: &'a AppState, user: &AuthUser) -> Result<Transaction<'a, Sqlite>, ApiError> {
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_tx(&mut tx, user).await?;
    Ok(tx)
}

async fn read_tx<'a>(state: &'a AppState, user: &AuthUser) -> Result<Transaction<'a, Sqlite>, ApiError> {
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_read_tx(&mut tx, user).await?;
    Ok(tx)
}

/// Caller's role in `org_id`. Non-members get the same 404 as unknown IDs.
async fn org_role_tx(
    tx: &mut Transaction<'_, Sqlite>,
    org_id: &str,
    user_id: &str,
) -> Result<String, ApiError> {
    if !crate::is_canonical_uuid(org_id) {
        return Err(ApiError::not_found());
    }
    sqlx::query_scalar("SELECT CASE WHEN is_editor THEN 'editor' ELSE role END FROM cloud_org_members WHERE org_id=? AND user_id=?")
        .bind(org_id)
        .bind(user_id)
        .fetch_optional(&mut **tx)
        .await
        .map_err(ApiError::internal)?
        .ok_or_else(ApiError::not_found)
}

fn is_manager(role: &str) -> bool {
    matches!(role, "owner" | "admin")
}

/// Organization roles are scoped to one organization. The legacy "member"
/// value is a viewer. These grants request access, never deliver a Vault key.
pub(crate) fn stored_org_role(role: &str) -> Result<&str, ApiError> {
    match role {
        "member" | "viewer" | "editor" => Ok("member"),
        "admin" => Ok("admin"),
        _ => Err(invalid("expected a viewer, editor or organization admin")),
    }
}

pub(crate) async fn apply_org_role_tx(
    tx: &mut Transaction<'_, Sqlite>,
    org_id: &str,
    member_id: &str,
    role: &str,
    actor: &str,
    now: i64,
) -> Result<(), ApiError> {
    let stored = if role == "owner" { "owner" } else { stored_org_role(role)? };
    sqlx::query("UPDATE cloud_org_members SET role=?,is_editor=? WHERE org_id=? AND user_id=?")
        .bind(stored).bind(role == "editor").bind(org_id).bind(member_id)
        .execute(&mut **tx).await.map_err(ApiError::internal)?;
    // An explicit role change updates direct access on attached Vaults.
    // Team grants are independent. The strongest grant still wins.
    let access = if matches!(role, "member" | "viewer") { "viewer" } else { "editor" };
    let stamp = cloud::epoch_rfc3339(now);
    let ids: Vec<String> = sqlx::query_scalar(
        "INSERT INTO cloud_vault_grants(vault_id,org_id,principal_type,principal_id,role,granted_by,created_at,updated_at) \
         SELECT vo.vault_id,vo.org_id,'user',?1,?2,?3,?4,?4 FROM cloud_vault_orgs vo JOIN vaults v ON v.vault_id=vo.vault_id \
         WHERE vo.org_id=?5 AND v.state='active' AND v.owner_user_id<>?1 \
         ON CONFLICT(vault_id,principal_type,principal_id) DO UPDATE SET role=excluded.role,granted_by=excluded.granted_by,updated_at=excluded.updated_at \
         WHERE cloud_vault_grants.role<>excluded.role RETURNING vault_id",
    )
    .bind(member_id).bind(access).bind(actor).bind(&stamp).bind(org_id)
    .fetch_all(&mut **tx).await.map_err(ApiError::internal)?;
    for id in ids {
        cloud::audit_tx(tx, cloud::AuditEntry::vault(&id, "vault.grant_set")
            .actor(actor).detail(format!("principal=user:{member_id} role={access}")), now).await?;
    }
    Ok(())
}

pub(crate) async fn bump_org_membership_tx(tx: &mut Transaction<'_, Sqlite>, org_id: &str) -> Result<(), ApiError> {
    sqlx::query("UPDATE cloud_organizations SET membership_revision=membership_revision+1 WHERE org_id=?")
        .bind(org_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    Ok(())
}

/// Grant changes in every Vault of an organization become visible to their
/// owners through `grants_revision`; pending invitations of users who are no
/// longer covered are cancelled immediately (they never received the key).
pub(crate) async fn reconcile_org_tx(tx: &mut Transaction<'_, Sqlite>, org_id: &str, now: i64) -> Result<(), ApiError> {
    sqlx::query("UPDATE cloud_vault_orgs SET grants_revision=grants_revision+1 WHERE org_id=?")
        .bind(org_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    let vaults: Vec<String> = sqlx::query_scalar("SELECT vault_id FROM cloud_vault_orgs WHERE org_id=?")
        .bind(org_id)
        .fetch_all(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    for vault_id in vaults {
        reconcile_vault_tx(tx, &vault_id, now).await?;
    }
    Ok(())
}

/// Recomputes the effective (union) coverage of every grant-derived member of
/// `vault_id` and restricts access immediately where grants no longer cover
/// it. Direct members (no provenance row) are never touched. Called in the
/// same transaction as every organization, team, grant or attachment change.
pub(crate) async fn reconcile_vault_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    now: i64,
) -> Result<(), ApiError> {
    let desired = desired_members_tx(tx, vault_id).await?;
    let sourced: Vec<(String, String, String)> = sqlx::query_as(
        "SELECT s.user_id,vm.role,vm.state FROM cloud_vault_member_sources s JOIN vault_members vm ON vm.vault_id=s.vault_id AND vm.user_id=s.user_id WHERE s.vault_id=?",
    )
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    for (user_id, signed_role, member_state) in sourced {
        let restriction = if !matches!(member_state.as_str(), "active" | "invited") || signed_role == "owner" {
            None
        } else {
            match desired.get(&user_id) {
                None => Some("none"),
                Some((role, _)) if role == "viewer" && signed_role == "editor" => Some("viewer"),
                Some(_) => None,
            }
        };
        match restriction {
            Some(max_role) => {
                sqlx::query(
                    "INSERT INTO cloud_member_restrictions(vault_id,user_id,max_role,updated_epoch) VALUES(?,?,?,?) \
                     ON CONFLICT(vault_id,user_id) DO UPDATE SET max_role=excluded.max_role,updated_epoch=excluded.updated_epoch",
                )
                .bind(vault_id)
                .bind(&user_id)
                .bind(max_role)
                .bind(now)
                .execute(&mut **tx)
                .await
                .map_err(ApiError::internal)?;
            }
            None => {
                sqlx::query("DELETE FROM cloud_member_restrictions WHERE vault_id=? AND user_id=?")
                    .bind(vault_id)
                    .bind(&user_id)
                    .execute(&mut **tx)
                    .await
                    .map_err(ApiError::internal)?;
            }
        }
    }
    // Credential visibility: a `none` restriction may hide the Vault's last
    // admin_visible member; its escrow deposits must not outlive that.
    crate::credential_visibility::prune_orphaned_escrow_tx(tx, vault_id).await?;
    cancel_uncovered_pending_tx(tx, vault_id, now).await
}

/// Users currently covered by a grant on `vault_id`, with the strongest role.
async fn desired_members_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
) -> Result<std::collections::BTreeMap<String, (String, Vec<String>)>, ApiError> {
    let rows = sqlx::query(
        "SELECT g.principal_id AS user_id,g.role,'user' AS via FROM cloud_vault_grants g JOIN cloud_org_members m ON m.org_id=g.org_id AND m.user_id=g.principal_id WHERE g.vault_id=? AND g.principal_type='user' \
         UNION ALL \
         SELECT tm.user_id,g.role,t.name AS via FROM cloud_vault_grants g JOIN cloud_teams t ON t.org_id=g.org_id AND t.team_id=g.principal_id JOIN cloud_team_members tm ON tm.team_id=t.team_id AND tm.org_id=t.org_id WHERE g.vault_id=? AND g.principal_type='team'",
    )
    .bind(vault_id)
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let mut desired: std::collections::BTreeMap<String, (String, Vec<String>)> = Default::default();
    for row in rows {
        let user_id: String = row.get("user_id");
        let role: String = row.get("role");
        let via: String = row.get("via");
        let entry = desired.entry(user_id).or_insert_with(|| (role.clone(), Vec::new()));
        if role == "editor" {
            entry.0 = "editor".into();
        }
        entry.1.push(via);
    }
    Ok(desired)
}

async fn cancel_uncovered_pending_tx(tx: &mut Transaction<'_, Sqlite>, vault_id: &str, now: i64) -> Result<(), ApiError> {
    let desired = desired_members_tx(tx, vault_id).await?;
    let pending: Vec<(String, String)> = sqlx::query_as(
        "SELECT d.delivery_id,d.recipient_user_id FROM cloud_key_deliveries d JOIN invitations i ON i.invitation_id=d.invitation_id WHERE d.vault_id=? AND i.accepted_at IS NULL",
    )
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    for (delivery_id, user_id) in pending {
        if desired.contains_key(&user_id) {
            continue;
        }
        // Expire the unaccepted invitation so the key envelope can no longer
        // be activated, and drop the sealed token.
        sqlx::query(
            "UPDATE invitations SET expires_at=? WHERE invitation_id=(SELECT invitation_id FROM cloud_key_deliveries WHERE delivery_id=?) AND accepted_at IS NULL",
        )
        .bind(
            chrono::DateTime::<chrono::Utc>::from_timestamp(now - 1, 0)
                .map(|t| t.to_rfc3339())
                .unwrap_or_default(),
        )
        .bind(&delivery_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
        sqlx::query("DELETE FROM cloud_key_deliveries WHERE delivery_id=?")
            .bind(&delivery_id)
            .execute(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// Organizations
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CreateOrgRequest {
    name: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RenameRequest {
    name: String,
    expected_revision: i64,
}

pub async fn list_orgs(State(state): State<AppState>, headers: HeaderMap) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = read_tx(&state, &user).await?;
    let rows = sqlx::query(
        "SELECT o.org_id,o.name,o.revision,CASE WHEN m.is_editor THEN 'editor' ELSE m.role END AS role,(SELECT COUNT(*) FROM cloud_org_members x WHERE x.org_id=o.org_id) AS members FROM cloud_organizations o JOIN cloud_org_members m ON m.org_id=o.org_id WHERE m.user_id=? ORDER BY o.name_key",
    )
    .bind(&user.user_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    let can_create = if crate::business::access::enabled(&state) {
        crate::business::access::require(&state, &user.user_id, crate::business::access::BUSINESS).await.is_ok()
    } else { state.cloud.config.org_creation_any || is_instance_admin(&state, &user).await? };
    Ok(Json(json!({
        "can_create": can_create,
        "organizations": rows.iter().map(|row| json!({
            "org_id": row.get::<String, _>("org_id"),
            "name": row.get::<String, _>("name"),
            "revision": row.get::<i64, _>("revision"),
            "role": row.get::<String, _>("role"),
            "member_count": row.get::<i64, _>("members"),
        })).collect::<Vec<_>>(),
    })))
}

async fn is_instance_admin(state: &AppState, user: &AuthUser) -> Result<bool, ApiError> {
    use crate::instance_roles::InstanceRole;
    Ok(matches!(
        crate::instance_roles::effective_role(state, &user.user_id).await?,
        Some(InstanceRole::Root | InstanceRole::Admin)
    ))
}

pub async fn create_org(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<CreateOrgRequest>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if !crate::business::access::enabled(&state) && !state.cloud.config.org_creation_any && !is_instance_admin(&state, &user).await? {
        return Err(ApiError::forbidden(
            "ORG_CREATION_RESTRICTED",
            "only instance administrators can create organizations on this server",
        ));
    }
    let (name, key) = normalize_name(&req.name)?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    let owned: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM cloud_org_members WHERE user_id=?")
        .bind(&user.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if owned >= MAX_ORGS_PER_USER {
        return Err(ApiError::conflict("ORG_LIMIT", "too many organizations"));
    }
    let org_id = uuid::Uuid::new_v4().to_string();
    let inserted = sqlx::query(
        "INSERT INTO cloud_organizations(org_id,name,name_key,created_by,created_at) VALUES(?,?,?,?,?) ON CONFLICT(name_key) DO NOTHING",
    )
    .bind(&org_id)
    .bind(&name)
    .bind(&key)
    .bind(&user.user_id)
    .bind(cloud::epoch_rfc3339(now))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if inserted.rows_affected() != 1 {
        return Err(ApiError::conflict("ORG_NAME_TAKEN", "an organization with this name exists"));
    }
    sqlx::query("INSERT INTO cloud_org_members(org_id,user_id,role,joined_at) VALUES(?,?,'owner',?)")
        .bind(&org_id)
        .bind(&user.user_id)
        .bind(cloud::epoch_rfc3339(now))
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    cloud::audit_tx(&mut tx, cloud::AuditEntry::org(&org_id, "org.created").actor(&user.user_id), now).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok((StatusCode::CREATED, Json(json!({"org_id": org_id, "name": name, "role": "owner", "revision": 1}))))
}

pub async fn get_org(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = read_tx(&state, &user).await?;
    let role = org_role_tx(&mut tx, &org_id, &user.user_id).await?;
    let org = sqlx::query("SELECT name,revision,membership_revision FROM cloud_organizations WHERE org_id=?")
        .bind(&org_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let members = sqlx::query(
        "SELECT m.user_id,u.username,CASE WHEN m.is_editor THEN 'editor' ELSE m.role END AS role,m.joined_at FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id WHERE m.org_id=? ORDER BY CASE m.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 ELSE 2 END,u.username",
    )
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let teams = sqlx::query("SELECT team_id,name,revision FROM cloud_teams WHERE org_id=? ORDER BY name_key")
        .bind(&org_id)
        .fetch_all(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let mut team_values = Vec::with_capacity(teams.len());
    for team in &teams {
        let team_id: String = team.get("team_id");
        let member_ids: Vec<String> = sqlx::query_scalar(
            "SELECT user_id FROM cloud_team_members WHERE org_id=? AND team_id=? ORDER BY user_id",
        )
        .bind(&org_id)
        .bind(&team_id)
        .fetch_all(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        team_values.push(json!({
            "team_id": team_id,
            "name": team.get::<String, _>("name"),
            "revision": team.get::<i64, _>("revision"),
            "member_user_ids": member_ids,
        }));
    }
    let vaults = sqlx::query(
        "SELECT vo.vault_id,u.username AS owner_username,vo.grants_revision FROM cloud_vault_orgs vo JOIN vaults v ON v.vault_id=vo.vault_id JOIN users u ON u.user_id=v.owner_user_id WHERE vo.org_id=? ORDER BY vo.attached_at",
    )
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "org_id": org_id,
        "name": org.get::<String, _>("name"),
        "revision": org.get::<i64, _>("revision"),
        "membership_revision": org.get::<i64, _>("membership_revision"),
        "organization_roles_v1": true,
        "role": role,
        "members": members.iter().map(|row| json!({
            "user_id": row.get::<String, _>("user_id"),
            "username": row.get::<String, _>("username"),
            "role": row.get::<String, _>("role"),
            "joined_at": row.get::<String, _>("joined_at"),
        })).collect::<Vec<_>>(),
        "teams": team_values,
        "vaults": vaults.iter().map(|row| json!({
            "vault_id": row.get::<String, _>("vault_id"),
            "owner_username": row.get::<String, _>("owner_username"),
            "grants_revision": row.get::<i64, _>("grants_revision"),
        })).collect::<Vec<_>>(),
    })))
}

pub async fn rename_org(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
    Json(req): Json<RenameRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let (name, key) = normalize_name(&req.name)?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let updated = sqlx::query(
        "UPDATE cloud_organizations SET name=?,name_key=?,revision=revision+1 WHERE org_id=? AND revision=? AND NOT EXISTS(SELECT 1 FROM cloud_organizations o WHERE o.name_key=? AND o.org_id<>?)",
    )
    .bind(&name)
    .bind(&key)
    .bind(&org_id)
    .bind(req.expected_revision)
    .bind(&key)
    .bind(&org_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::conflict("ORG_REVISION_CONFLICT", "organization changed or the name is taken"));
    }
    cloud::audit_tx(&mut tx, cloud::AuditEntry::org(&org_id, "org.renamed").actor(&user.user_id), now).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"org_id": org_id, "name": name, "revision": req.expected_revision + 1})))
}

pub async fn delete_org(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = write_tx(&state, &user).await?;
    if org_role_tx(&mut tx, &org_id, &user.user_id).await? != "owner" {
        return Err(ApiError::forbidden("ORG_ROLE_REQUIRED", "organization owner role is required"));
    }
    let vaults: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM cloud_vault_orgs WHERE org_id=?")
        .bind(&org_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if vaults > 0 {
        return Err(ApiError::conflict(
            "ORG_HAS_VAULTS",
            "detach every Vault before deleting the organization",
        ));
    }
    sqlx::query("DELETE FROM cloud_organizations WHERE org_id=?")
        .bind(&org_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"deleted": true})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MemberRoleRequest {
    role: String,
}

pub async fn set_member_role(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((org_id, member_id)): Path<(String, String)>,
    Json(req): Json<MemberRoleRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if req.role != "owner" {
        stored_org_role(&req.role)?;
    }
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    let my_role = org_role_tx(&mut tx, &org_id, &user.user_id).await?;
    let target_role: String = sqlx::query_scalar("SELECT CASE WHEN is_editor THEN 'editor' ELSE role END FROM cloud_org_members WHERE org_id=? AND user_id=?")
        .bind(&org_id)
        .bind(&member_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(ApiError::internal)?
        .ok_or_else(ApiError::not_found)?;
    // Admins manage members/admins; only owners touch owner roles.
    let allowed = match my_role.as_str() {
        "owner" => true,
        "admin" => target_role != "owner" && req.role != "owner",
        _ => false,
    };
    if !allowed {
        return Err(org_role_required());
    }
    if target_role == "owner" && req.role != "owner" {
        require_other_active_owner_tx(&mut tx, &org_id, &member_id).await?;
    }
    apply_org_role_tx(&mut tx, &org_id, &member_id, &req.role, &user.user_id, now).await?;
    reconcile_org_tx(&mut tx, &org_id, now).await?;
    bump_org_membership_tx(&mut tx, &org_id).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "org.member_role_changed")
            .actor(&user.user_id)
            .detail(format!("user_id={member_id} role={}", req.role)),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"user_id": member_id, "role": req.role})))
}

#[derive(Deserialize)]
pub struct RemoveMemberQuery {
    detach_vaults: Option<bool>,
}

/// Removes a member (or the caller leaves). Their team memberships and user
/// grants go immediately; pending (unaccepted) Vault invitations are
/// cancelled; Vaults they own are detached; and Vault owners see the
/// grant-derived members that now need key rotation.
pub async fn remove_member(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((org_id, member_id)): Path<(String, String)>,
    Query(query): Query<RemoveMemberQuery>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    let my_role = org_role_tx(&mut tx, &org_id, &user.user_id).await?;
    let target_role: String = sqlx::query_scalar("SELECT CASE WHEN is_editor THEN 'editor' ELSE role END FROM cloud_org_members WHERE org_id=? AND user_id=?")
        .bind(&org_id)
        .bind(&member_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(ApiError::internal)?
        .ok_or_else(ApiError::not_found)?;
    let leaving = member_id == user.user_id;
    let allowed = leaving
        || match my_role.as_str() {
            "owner" => true,
            "admin" => target_role != "owner",
            _ => false,
        };
    if !allowed {
        return Err(org_role_required());
    }
    if target_role == "owner" {
        require_other_active_owner_tx(&mut tx, &org_id, &member_id).await?;
    }
    if query.detach_vaults == Some(false) {
        require_owns_no_attached_vault_tx(&mut tx, &org_id, &member_id).await?;
    }
    drop_member_tx(&mut tx, &org_id, &member_id, Some(&user.user_id), now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, if leaving { "org.member_left" } else { "org.member_removed" })
            .actor(&user.user_id)
            .detail(format!("user_id={member_id}")),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"removed": true})))
}

pub(crate) async fn require_other_active_owner_tx(
    tx: &mut Transaction<'_, Sqlite>,
    org_id: &str,
    member_id: &str,
) -> Result<(), ApiError> {
    let other: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id WHERE m.org_id=? AND m.user_id<>? AND m.role='owner' AND u.status='active')",
    )
    .bind(org_id)
    .bind(member_id)
    .fetch_one(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    if other {
        Ok(())
    } else {
        Err(ApiError::conflict("ORG_LAST_OWNER", "an organization needs at least one owner"))
    }
}

/// True when some organization with other members has no active owner besides
/// `user_id`, so that account must hand ownership over before it goes.
pub(crate) async fn is_sole_active_owner_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: &str,
) -> Result<bool, ApiError> {
    sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM cloud_org_members me WHERE me.user_id=?1 AND me.role='owner' \
         AND EXISTS(SELECT 1 FROM cloud_org_members m WHERE m.org_id=me.org_id AND m.user_id<>?1) \
         AND NOT EXISTS(SELECT 1 FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id WHERE m.org_id=me.org_id AND m.user_id<>?1 AND m.role='owner' AND u.status='active'))",
    )
    .bind(user_id)
    .fetch_one(&mut **tx)
    .await
    .map_err(ApiError::internal)
}

/// Everything that follows from a member going: their Vaults leave the
/// organization, their user grants and memberships are removed, and every
/// Vault of the organization is reconciled. The caller audits the departure.
pub(crate) async fn drop_member_tx(
    tx: &mut Transaction<'_, Sqlite>,
    org_id: &str,
    member_id: &str,
    actor: Option<&str>,
    now: i64,
) -> Result<(), ApiError> {
    // Vaults owned by the departing member leave the organization with them;
    // their grant-derived members lose coverage immediately.
    let leaving_vaults: Vec<String> = sqlx::query_scalar(
        "DELETE FROM cloud_vault_orgs WHERE org_id=? AND vault_id IN (SELECT vault_id FROM vaults WHERE owner_user_id=?) RETURNING vault_id",
    )
    .bind(org_id)
    .bind(member_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    for vault_id in &leaving_vaults {
        reconcile_vault_tx(tx, vault_id, now).await?;
        let mut entry = cloud::AuditEntry::org(org_id, "org.vault_detached").detail(format!("vault_id={vault_id}"));
        entry.actor_user_id = actor;
        cloud::audit_tx(tx, entry, now).await?;
    }
    sqlx::query("DELETE FROM cloud_vault_grants WHERE org_id=? AND principal_type='user' AND principal_id=?")
        .bind(org_id)
        .bind(member_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    sqlx::query("DELETE FROM cloud_org_members WHERE org_id=? AND user_id=?")
        .bind(org_id)
        .bind(member_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    bump_org_membership_tx(tx, org_id).await?;
    reconcile_org_tx(tx, org_id, now).await
}

/// Must run in the account purge transaction, after the account's own Vaults
/// are deleted and before its user row is: `created_by`, `attached_by` and
/// `granted_by` cascade from `users` and would take other people's data along.
/// Runs regardless of whether organizations are enabled.
pub(crate) async fn release_purged_account_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: &str,
    now: i64,
) -> Result<(), ApiError> {
    let orgs: Vec<(String, bool)> = sqlx::query_as(
        "SELECT o.org_id,EXISTS(SELECT 1 FROM cloud_org_members m WHERE m.org_id=o.org_id AND m.user_id=?1) FROM cloud_organizations o \
         WHERE o.created_by=?1 OR o.org_id IN (SELECT org_id FROM cloud_org_members WHERE user_id=?1) ORDER BY o.org_id",
    )
    .bind(user_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    for (org_id, is_member) in orgs {
        if is_member {
            drop_member_tx(tx, &org_id, user_id, None, now).await?;
            cloud::audit_tx(
                tx,
                cloud::AuditEntry::org(&org_id, "org.member_left").detail(format!("user_id={user_id}")),
                now,
            )
            .await?;
        }
        let successor: Option<String> = sqlx::query_scalar(
            "SELECT m.user_id FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id WHERE m.org_id=? AND m.user_id<>? \
             ORDER BY (m.role='owner') DESC,(u.status='active') DESC,m.joined_at,m.user_id LIMIT 1",
        )
        .bind(&org_id)
        .bind(user_id)
        .fetch_optional(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
        if let Some(successor) = successor {
            sqlx::query("UPDATE cloud_organizations SET created_by=? WHERE org_id=? AND created_by=?")
                .bind(successor)
                .bind(&org_id)
                .bind(user_id)
                .execute(&mut **tx)
                .await
                .map_err(ApiError::internal)?;
            continue;
        }
        // Nobody is left. Vaults still attached belong to other people: detach
        // them like `detach_vault` so grant-derived members are restricted.
        let attached: Vec<String> = sqlx::query_scalar("DELETE FROM cloud_vault_orgs WHERE org_id=? RETURNING vault_id")
            .bind(&org_id)
            .fetch_all(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
        for vault_id in &attached {
            reconcile_vault_tx(tx, vault_id, now).await?;
            cloud::audit_tx(
                tx,
                cloud::AuditEntry::vault(vault_id, "vault.detached_from_org").detail(format!("org_id={org_id}")),
                now,
            )
            .await?;
        }
        sqlx::query("DELETE FROM cloud_organizations WHERE org_id=?")
            .bind(&org_id)
            .execute(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    }
    for statement in [
        "UPDATE cloud_vault_orgs SET attached_by=(SELECT owner_user_id FROM vaults v WHERE v.vault_id=cloud_vault_orgs.vault_id) WHERE attached_by=?",
        "UPDATE cloud_vault_grants SET granted_by=(SELECT owner_user_id FROM vaults v WHERE v.vault_id=cloud_vault_grants.vault_id) WHERE granted_by=?",
    ] {
        sqlx::query(statement)
            .bind(user_id)
            .execute(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// Offboarding and open work
// ---------------------------------------------------------------------------

/// Removing this member would take their Vaults out of the organization.
pub(crate) async fn require_owns_no_attached_vault_tx(
    tx: &mut Transaction<'_, Sqlite>,
    org_id: &str,
    member_id: &str,
) -> Result<(), ApiError> {
    let owns: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM cloud_vault_orgs o JOIN vaults v ON v.vault_id=o.vault_id WHERE o.org_id=? AND v.owner_user_id=?)",
    )
    .bind(org_id)
    .bind(member_id)
    .fetch_one(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    if owns {
        Err(ApiError::conflict(
            "MEMBER_OWNS_VAULTS",
            "this member owns Vaults the organization would lose",
        ))
    } else {
        Ok(())
    }
}

/// Accounts that can use the Vault key: active members of an active account
/// whose access is not blocked.
macro_rules! key_holders {
    () => {
        "vault_members vm JOIN users u ON u.user_id=vm.user_id AND u.status='active' \
         WHERE vm.state='active' AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions r \
         WHERE r.vault_id=vm.vault_id AND r.user_id=vm.user_id AND r.max_role='none')"
    };
}

/// Organizations, owned team Vaults and outstanding key rotations of one
/// account, limited to `org` when given.
pub(crate) async fn offboarding_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: &str,
    org: Option<&str>,
) -> Result<Value, ApiError> {
    let organizations = sqlx::query(
        "SELECT o.org_id,o.name,CASE WHEN m.is_editor THEN 'editor' ELSE m.role END AS role,(m.role='owner' AND NOT EXISTS(SELECT 1 FROM cloud_org_members x JOIN users u ON u.user_id=x.user_id \
         WHERE x.org_id=m.org_id AND x.user_id<>m.user_id AND x.role='owner' AND u.status='active')) AS sole \
         FROM cloud_org_members m JOIN cloud_organizations o ON o.org_id=m.org_id \
         WHERE m.user_id=?1 AND (?2 IS NULL OR m.org_id=?2) ORDER BY o.name_key",
    )
    .bind(user_id)
    .bind(org)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let vaults = sqlx::query(concat!(
        "SELECT w.vault_id,o.org_id,o.name,(SELECT COUNT(*) FROM ",
        key_holders!(),
        " AND vm.vault_id=w.vault_id AND vm.user_id<>w.owner_user_id) AS holders \
         FROM cloud_vault_orgs a JOIN vaults w ON w.vault_id=a.vault_id JOIN cloud_organizations o ON o.org_id=a.org_id \
         WHERE w.owner_user_id=?1 AND (?2 IS NULL OR a.org_id=?2) ORDER BY o.name_key,w.vault_id",
    ))
    .bind(user_id)
    .bind(org)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let sourced = sqlx::query(
        "SELECT w.vault_id,a.org_id,u.username AS owner_username FROM cloud_vault_member_sources s \
         JOIN vaults w ON w.vault_id=s.vault_id AND w.state='active' JOIN users u ON u.user_id=w.owner_user_id \
         LEFT JOIN cloud_vault_orgs a ON a.vault_id=w.vault_id \
         WHERE s.user_id=?1 AND (?2 IS NULL OR a.org_id=?2) ORDER BY w.vault_id",
    )
    .bind(user_id)
    .bind(org)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let mut owned = Vec::with_capacity(vaults.len());
    for row in &vaults {
        let vault_id: String = row.get("vault_id");
        owned.push(json!({
            "managers": crate::vault_managers::manager_names_tx(tx, &vault_id).await?,
            "vault_id": vault_id,
            "org_id": row.get::<String, _>("org_id"),
            "org_name": row.get::<String, _>("name"),
            "other_key_holders": row.get::<i64, _>("holders"),
        }));
    }
    let mut rotations = Vec::new();
    for row in &sourced {
        let vault_id: String = row.get("vault_id");
        if pending_removals_tx(tx, &vault_id).await?.iter().any(|(id, _)| id == user_id) {
            rotations.push(json!({
                "vault_id": vault_id,
                "org_id": row.get::<Option<String>, _>("org_id"),
                "owner_username": row.get::<String, _>("owner_username"),
                "state": "pending",
            }));
        }
    }
    Ok(json!({
        "organizations": organizations.iter().map(|row| json!({
            "org_id": row.get::<String, _>("org_id"),
            "name": row.get::<String, _>("name"),
            "role": row.get::<String, _>("role"),
            "sole_active_owner": row.get::<bool, _>("sole"),
        })).collect::<Vec<_>>(),
        "owned_team_vaults": owned,
        "rotations": rotations,
    }))
}

/// Works for former members too: their key rotations stay listed. An account
/// with nothing in this organization gets empty lists.
pub async fn member_offboarding(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((org_id, member_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = read_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    if !crate::is_canonical_uuid(&member_id) {
        return Err(ApiError::not_found());
    }
    let response = offboarding_tx(&mut tx, &member_id, Some(&org_id)).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(response))
}

const MAX_TODO_ENTRIES: usize = 200;

pub async fn org_todo(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = read_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let vaults = sqlx::query(concat!(
        "SELECT w.vault_id,o.username AS owner_username,o.status AS owner_status,(SELECT COUNT(*) FROM ",
        key_holders!(),
        " AND vm.vault_id=w.vault_id) AS holders \
         FROM cloud_vault_orgs a JOIN vaults w ON w.vault_id=a.vault_id AND w.state='active' \
         JOIN users o ON o.user_id=w.owner_user_id WHERE a.org_id=? ORDER BY a.attached_at,w.vault_id",
    ))
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let (mut waiting, mut rotations, mut single, mut inactive) = (Vec::new(), Vec::new(), Vec::new(), Vec::new());
    for row in &vaults {
        let vault_id: String = row.get("vault_id");
        let owner: String = row.get("owner_username");
        let entry = json!({"vault_id": vault_id, "owner_username": owner});
        if row.get::<i64, _>("holders") <= 1 && single.len() < MAX_TODO_ENTRIES {
            single.push(entry.clone());
        }
        if row.get::<String, _>("owner_status") != "active" && inactive.len() < MAX_TODO_ENTRIES {
            let mut entry = entry.clone();
            entry["managers"] =
                json!(crate::vault_managers::manager_names_tx(&mut tx, &vault_id).await?);
            inactive.push(entry);
        }
        if waiting.len() < MAX_TODO_ENTRIES {
            let usernames: Vec<String> = pending_additions_tx(&mut tx, &vault_id, now)
                .await?
                .into_iter()
                .filter(|addition| addition.status == "waiting_for_owner")
                .map(|addition| addition.username)
                .collect();
            if !usernames.is_empty() {
                let mut entry = entry.clone();
                entry["usernames"] = json!(usernames);
                waiting.push(entry);
            }
        }
        if rotations.len() < MAX_TODO_ENTRIES {
            let mut usernames = Vec::new();
            for (user_id, _) in pending_removals_tx(&mut tx, &vault_id).await? {
                let username: Option<String> = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
                    .bind(&user_id)
                    .fetch_optional(&mut *tx)
                    .await
                    .map_err(ApiError::internal)?;
                usernames.extend(username);
            }
            if !usernames.is_empty() {
                usernames.sort();
                let mut entry = entry.clone();
                entry["usernames"] = json!(usernames);
                rotations.push(entry);
            }
        }
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "waiting_for_owner": waiting,
        "rotations": rotations,
        "single_key_holder": single,
        "inactive_owner": inactive,
    })))
}

// ---------------------------------------------------------------------------
// Activity log
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
pub struct OrgAuditQuery {
    limit: Option<String>,
    before: Option<String>,
}

/// `key=value` pairs of an audit detail written by this module.
fn detail_field<'a>(detail: &'a str, key: &str) -> Option<&'a str> {
    detail
        .split(' ')
        .find_map(|part| part.split_once('=').filter(|(name, _)| *name == key).map(|(_, value)| value))
}

fn audit_subject(detail: &str) -> Option<(&'static str, &str)> {
    if let Some((kind, id)) = detail_field(detail, "principal").and_then(|value| value.split_once(':')) {
        return match kind {
            "user" => Some(("user", id)),
            "team" => Some(("team", id)),
            _ => None,
        };
    }
    [("team_id", "team"), ("user_id", "user"), ("vault_id", "vault"), ("invitation_id", "invitation")]
        .into_iter()
        .find_map(|(key, kind)| detail_field(detail, key).map(|id| (kind, id)))
}

pub async fn org_audit(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
    Query(query): Query<OrgAuditQuery>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let limit = crate::admin::parse_page_number(query.limit.as_deref(), 50, 1, 100, "INVALID_LIMIT")?;
    let before = match query.before.as_deref() {
        None => i64::MAX,
        Some(value) => value
            .parse::<i64>()
            .ok()
            .filter(|value| *value > 0)
            .ok_or_else(|| ApiError::bad_request("INVALID_CURSOR", "pagination value is invalid"))?,
    };
    let mut tx = read_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let mut rows = sqlx::query(
        "SELECT e.event_id,e.action,e.result,e.detail,e.occurred_epoch,u.username AS actor FROM cloud_audit_events e LEFT JOIN users u ON u.user_id=e.actor_user_id WHERE e.scope_type='org' AND e.scope_id=? AND e.event_id<? ORDER BY e.event_id DESC LIMIT ?",
    )
    .bind(&org_id)
    .bind(before)
    .bind(i64::from(limit) + 1)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let more = rows.len() > limit as usize;
    rows.truncate(limit as usize);
    let mut events = Vec::with_capacity(rows.len());
    for row in &rows {
        let detail: String = row.get::<Option<String>, _>("detail").unwrap_or_default();
        let subject = audit_subject(&detail);
        let name_query = match subject {
            Some(("user", _)) => Some("SELECT username FROM users WHERE user_id=?1"),
            Some(("team", _)) => Some("SELECT name FROM cloud_teams WHERE team_id=?1 AND org_id=?2"),
            Some(("invitation", _)) => Some(
                "SELECT u.username FROM cloud_org_invitations i JOIN users u ON u.user_id=i.intended_user_id WHERE i.invitation_id=?1 AND i.org_id=?2",
            ),
            _ => None,
        };
        let subject_name: Option<String> = match (name_query, subject) {
            (Some(sql), Some((_, id))) => {
                let mut name = sqlx::query_scalar(sql).bind(id);
                if sql.contains("?2") {
                    name = name.bind(&org_id);
                }
                name.fetch_optional(&mut *tx).await.map_err(ApiError::internal)?
            }
            _ => None,
        };
        events.push(json!({
            "event_id": row.get::<i64, _>("event_id"),
            "action": row.get::<String, _>("action"),
            "result": row.get::<String, _>("result"),
            "actor_username": row.get::<Option<String>, _>("actor"),
            "subject_type": subject.map(|(kind, _)| kind),
            "subject_name": subject_name,
            "subject_id": subject.map(|(_, id)| id),
            "vault_id": detail_field(&detail, "vault_id"),
            "role": detail_field(&detail, "role"),
            "occurred_at": cloud::epoch_rfc3339(row.get("occurred_epoch")),
        }));
    }
    tx.commit().await.map_err(ApiError::internal)?;
    let next_before = rows.last().filter(|_| more).map(|row| row.get::<i64, _>("event_id"));
    Ok(Json(json!({"events": events, "next_before": next_before})))
}

// ---------------------------------------------------------------------------
// Invitations
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CreateInvitationRequest {
    role: String,
    #[serde(default)]
    intended_username: Option<String>,
    #[serde(default)]
    team_id: Option<String>,
    #[serde(default)]
    expires_in_seconds: Option<i64>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TokenRequest {
    token: String,
}

pub async fn create_invitation(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
    Json(req): Json<CreateInvitationRequest>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = write_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let result = create_invitation_tx(&mut tx, &org_id, &user, req).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(result)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AdminCreateInvitationRequest {
    role: String,
    intended_username: Option<String>,
    team_id: Option<String>,
    expires_in_seconds: Option<i64>,
    login_verifier: Option<String>,
}

pub async fn admin_create_invitation(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<std::net::SocketAddr>>>,
    Path(org_id): Path<String>,
    Json(req): Json<AdminCreateInvitationRequest>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    use crate::instance_roles::{self, InstanceCapability};
    require_ready(&state)?;
    let user = crate::auth::authenticate(&state, &headers).await?;
    instance_roles::precheck_instance_capability(&state, &user.user_id, InstanceCapability::OrganizationsWrite).await?;
    let step = instance_roles::step_up(&state, &user, req.login_verifier.as_deref(), instance_roles::peer_address(peer)).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor = instance_roles::require_instance_capability_write_tx(&mut tx, &state, &user, InstanceCapability::OrganizationsWrite).await?;
    step.confirm_unless_root_tx(&mut tx, &user.user_id, actor).await?;
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_organizations WHERE org_id=?)")
        .bind(&org_id).fetch_one(&mut *tx).await.map_err(ApiError::internal)?;
    if !exists { return Err(ApiError::not_found()); }
    let result = create_invitation_tx(&mut tx, &org_id, &user, CreateInvitationRequest {
        role: req.role, intended_username: req.intended_username, team_id: req.team_id,
        expires_in_seconds: req.expires_in_seconds,
    }).await?;
    crate::audit::record_instance_admin_event_tx(
        &mut tx, &state, &user.user_id, &user.device_id,
        "instance.organization_invitation_created", "organization", Some(&org_id), cloud::now_epoch(),
    ).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(result)
}

async fn create_invitation_tx(
    tx: &mut Transaction<'_, Sqlite>, org_id: &str, user: &AuthUser, req: CreateInvitationRequest,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    let stored_role = stored_org_role(&req.role)?;
    let lifetime = req.expires_in_seconds.unwrap_or(DEFAULT_INVITATION_SECONDS);
    if !(300..=MAX_INVITATION_SECONDS).contains(&lifetime) {
        return Err(invalid("invitation lifetime must be between 5 minutes and 14 days"));
    }
    let now = cloud::now_epoch();
    let intended_user_id = match req.intended_username.as_deref() {
        Some(name) => {
            let normalized = crate::auth::normalized_username(name).map_err(|_| invalid("username is invalid"))?;
            Some(
                sqlx::query_scalar::<_, String>("SELECT user_id FROM users WHERE (username=?1 OR email=?1) AND status='active'")
                    .bind(normalized)
                    .fetch_optional(&mut **tx)
                    .await
                    .map_err(ApiError::internal)?
                    .ok_or_else(|| {
                        ApiError::new(
                            StatusCode::NOT_FOUND,
                            "ACCOUNT_NOT_FOUND",
                            "no active account has this username or email; ask an instance administrator for an account invitation first",
                        )
                    })?,
            )
        }
        None => None,
    };
    if let Some(team_id) = req.team_id.as_deref() {
        let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_teams WHERE org_id=? AND team_id=?)")
            .bind(&org_id)
            .bind(team_id)
            .fetch_one(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
        if !exists {
            return Err(ApiError::not_found());
        }
    }
    let token = cloud::random_token();
    let invitation_id = uuid::Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO cloud_org_invitations(invitation_id,org_id,token_hash,role,is_editor,intended_user_id,team_id,created_by,created_epoch,expires_epoch) VALUES(?,?,?,?,?,?,?,?,?,?)",
    )
    .bind(&invitation_id)
    .bind(&org_id)
    .bind(cloud::token_hash(&token))
    .bind(stored_role)
    .bind(req.role == "editor")
    .bind(&intended_user_id)
    .bind(&req.team_id)
    .bind(&user.user_id)
    .bind(now)
    .bind(now + lifetime)
    .execute(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    cloud::audit_tx(
        tx,
        cloud::AuditEntry::org(org_id, "org.invitation_created")
            .actor(&user.user_id)
            .detail(format!("invitation_id={invitation_id} role={}", req.role)),
        now,
    )
    .await?;
    Ok((
        StatusCode::CREATED,
        Json(json!({
            "invitation_id": invitation_id,
            "token": token,
            "join_path": "/join",
            "expires_at": cloud::epoch_rfc3339(now + lifetime),
            "role": req.role,
        })),
    ))
}

pub async fn list_invitations(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = read_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let rows = sqlx::query(
        "SELECT i.invitation_id,CASE WHEN i.is_editor THEN 'editor' ELSE i.role END AS role,i.team_id,i.created_epoch,i.expires_epoch,i.consumed_epoch,i.revoked_epoch,iu.username AS intended,cu.username AS consumed FROM cloud_org_invitations i LEFT JOIN users iu ON iu.user_id=i.intended_user_id LEFT JOIN users cu ON cu.user_id=i.consumed_by WHERE i.org_id=? ORDER BY i.created_epoch DESC LIMIT 200",
    )
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"invitations": rows.iter().map(|row| {
        let consumed: Option<i64> = row.get("consumed_epoch");
        let revoked: Option<i64> = row.get("revoked_epoch");
        let expires: i64 = row.get("expires_epoch");
        let status = if revoked.is_some() { "revoked" } else if consumed.is_some() { "accepted" } else if expires <= now { "expired" } else { "pending" };
        json!({
            "invitation_id": row.get::<String, _>("invitation_id"),
            "role": row.get::<String, _>("role"),
            "team_id": row.get::<Option<String>, _>("team_id"),
            "intended_username": row.get::<Option<String>, _>("intended"),
            "accepted_by_username": row.get::<Option<String>, _>("consumed"),
            "created_at": cloud::epoch_rfc3339(row.get("created_epoch")),
            "expires_at": cloud::epoch_rfc3339(expires),
            "status": status,
        })
    }).collect::<Vec<_>>()})))
}

pub async fn revoke_invitation(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((org_id, invitation_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let updated = sqlx::query(
        "UPDATE cloud_org_invitations SET revoked_epoch=? WHERE invitation_id=? AND org_id=? AND consumed_epoch IS NULL AND revoked_epoch IS NULL",
    )
    .bind(now)
    .bind(&invitation_id)
    .bind(&org_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::not_found());
    }
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "org.invitation_revoked")
            .actor(&user.user_id)
            .detail(format!("invitation_id={invitation_id}")),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"revoked": true})))
}

fn invitation_unavailable() -> ApiError {
    ApiError::new(StatusCode::NOT_FOUND, "ORG_INVITATION_UNAVAILABLE", "this invitation is not available")
}

pub async fn inspect_invitation(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<TokenRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if !cloud::is_token(&req.token) {
        return Err(invitation_unavailable());
    }
    let now = cloud::now_epoch();
    state
        .cloud
        .rate
        .check(&format!("org_invite:{}", user.user_id), 30, 60, now)
        .map_err(|retry| ApiError::new(StatusCode::TOO_MANY_REQUESTS, "RATE_LIMITED", "too many requests").with_retry_after(retry))?;
    let mut tx = read_tx(&state, &user).await?;
    let row = sqlx::query(
        "SELECT i.org_id,o.name,CASE WHEN i.is_editor THEN 'editor' ELSE i.role END AS role,i.expires_epoch,i.consumed_epoch,i.revoked_epoch,i.intended_user_id,u.username AS inviter FROM cloud_org_invitations i JOIN cloud_organizations o ON o.org_id=i.org_id JOIN users u ON u.user_id=i.created_by WHERE i.token_hash=?",
    )
    .bind(cloud::token_hash(&req.token))
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    let Some(row) = row else {
        return Err(invitation_unavailable());
    };
    let intended: Option<String> = row.get("intended_user_id");
    if row.get::<Option<i64>, _>("revoked_epoch").is_some()
        || row.get::<Option<i64>, _>("consumed_epoch").is_some()
        || row.get::<i64, _>("expires_epoch") <= now
        || intended.as_deref().is_some_and(|id| id != user.user_id)
    {
        return Err(invitation_unavailable());
    }
    Ok(Json(json!({
        "org_id": row.get::<String, _>("org_id"),
        "name": row.get::<String, _>("name"),
        "role": row.get::<String, _>("role"),
        "invited_by": row.get::<String, _>("inviter"),
        "expires_at": cloud::epoch_rfc3339(row.get("expires_epoch")),
    })))
}

pub async fn accept_invitation(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<TokenRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if !cloud::is_token(&req.token) {
        return Err(invitation_unavailable());
    }
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    // Atomic one-use consumption bound to the intended account (if any).
    let row = sqlx::query(
        "UPDATE cloud_org_invitations SET consumed_epoch=?,consumed_by=? WHERE token_hash=? AND consumed_epoch IS NULL AND revoked_epoch IS NULL AND expires_epoch>? AND (intended_user_id IS NULL OR intended_user_id=?) RETURNING invitation_id,org_id,role,is_editor,team_id,created_by",
    )
    .bind(now)
    .bind(&user.user_id)
    .bind(cloud::token_hash(&req.token))
    .bind(now)
    .bind(&user.user_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let Some(row) = row else {
        return Err(invitation_unavailable());
    };
    let org_id: String = row.get("org_id");
    let role: String = if row.get::<bool, _>("is_editor") { "editor".into() } else { row.get("role") };
    let team_id: Option<String> = row.get("team_id");
    let members: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM cloud_org_members WHERE org_id=?")
        .bind(&org_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if members >= MAX_ORG_MEMBERS {
        return Err(ApiError::conflict("ORG_MEMBER_LIMIT", "organization member limit reached"));
    }
    let existing: Option<String> = sqlx::query_scalar("SELECT CASE WHEN is_editor THEN 'editor' ELSE role END FROM cloud_org_members WHERE org_id=? AND user_id=?")
        .bind(&org_id)
        .bind(&user.user_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if existing.is_none() {
        sqlx::query("INSERT INTO cloud_org_members(org_id,user_id,role,joined_at) VALUES(?,?,?,?)")
            .bind(&org_id)
            .bind(&user.user_id)
            .bind(stored_org_role(&role)?)
            .bind(cloud::epoch_rfc3339(now))
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        apply_org_role_tx(&mut tx, &org_id, &user.user_id, &role, row.get("created_by"), now).await?;
    }
    if let Some(team_id) = team_id.as_deref() {
        sqlx::query("INSERT OR IGNORE INTO cloud_team_members(org_id,team_id,user_id,added_at) VALUES(?,?,?,?)")
            .bind(&org_id)
            .bind(team_id)
            .bind(&user.user_id)
            .bind(cloud::epoch_rfc3339(now))
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    }
    bump_org_membership_tx(&mut tx, &org_id).await?;
    reconcile_org_tx(&mut tx, &org_id, now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "org.invitation_accepted")
            .actor(&user.user_id)
            .detail(format!("invitation_id={} role={role}", row.get::<String, _>("invitation_id"))),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "org_id": org_id,
        "role": existing.unwrap_or(role),
        "joined": true,
        // Joining never grants a Vault key: Vault owners still have to
        // distribute keys to the new member's devices explicitly.
        "vault_keys_pending": true,
    })))
}

// ---------------------------------------------------------------------------
// Teams
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TeamMembersRequest {
    user_ids: Vec<String>,
    expected_revision: i64,
}

pub async fn create_team(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
    Json(req): Json<CreateOrgRequest>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let (name, key) = normalize_name(&req.name)?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let teams: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM cloud_teams WHERE org_id=?")
        .bind(&org_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if teams >= MAX_TEAMS_PER_ORG {
        return Err(ApiError::conflict("TEAM_LIMIT", "too many teams"));
    }
    let team_id = uuid::Uuid::new_v4().to_string();
    let inserted = sqlx::query(
        "INSERT INTO cloud_teams(org_id,team_id,name,name_key,created_at) VALUES(?,?,?,?,?) ON CONFLICT(org_id,name_key) DO NOTHING",
    )
    .bind(&org_id)
    .bind(&team_id)
    .bind(&name)
    .bind(&key)
    .bind(cloud::epoch_rfc3339(now))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if inserted.rows_affected() != 1 {
        return Err(ApiError::conflict("TEAM_NAME_TAKEN", "a team with this name exists"));
    }
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "team.created").actor(&user.user_id).detail(format!("team_id={team_id}")),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok((StatusCode::CREATED, Json(json!({"team_id": team_id, "name": name, "revision": 1, "member_user_ids": []}))))
}

pub async fn rename_team(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((org_id, team_id)): Path<(String, String)>,
    Json(req): Json<RenameRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let (name, key) = normalize_name(&req.name)?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let updated = sqlx::query(
        "UPDATE cloud_teams SET name=?,name_key=?,revision=revision+1 WHERE org_id=? AND team_id=? AND revision=? AND NOT EXISTS(SELECT 1 FROM cloud_teams t WHERE t.org_id=? AND t.name_key=? AND t.team_id<>?)",
    )
    .bind(&name)
    .bind(&key)
    .bind(&org_id)
    .bind(&team_id)
    .bind(req.expected_revision)
    .bind(&org_id)
    .bind(&key)
    .bind(&team_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::conflict("TEAM_REVISION_CONFLICT", "team changed or the name is taken"));
    }
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "team.renamed").actor(&user.user_id).detail(format!("team_id={team_id}")),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"team_id": team_id, "name": name, "revision": req.expected_revision + 1})))
}

pub async fn delete_team(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((org_id, team_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    sqlx::query("DELETE FROM cloud_vault_grants WHERE org_id=? AND principal_type='team' AND principal_id=?")
        .bind(&org_id)
        .bind(&team_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    // The invitations' ON DELETE SET NULL would null their org_id as well.
    sqlx::query("UPDATE cloud_org_invitations SET team_id=NULL WHERE org_id=? AND team_id=?")
        .bind(&org_id)
        .bind(&team_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let deleted = sqlx::query("DELETE FROM cloud_teams WHERE org_id=? AND team_id=?")
        .bind(&org_id)
        .bind(&team_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if deleted.rows_affected() != 1 {
        return Err(ApiError::not_found());
    }
    reconcile_org_tx(&mut tx, &org_id, now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "team.deleted").actor(&user.user_id).detail(format!("team_id={team_id}")),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"deleted": true})))
}

pub async fn replace_team_members(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((org_id, team_id)): Path<(String, String)>,
    Json(req): Json<TeamMembersRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if req.user_ids.len() > MAX_ORG_MEMBERS as usize {
        return Err(invalid("too many team members"));
    }
    let mut ids = req.user_ids.clone();
    ids.sort();
    ids.dedup();
    if ids.len() != req.user_ids.len() || ids.iter().any(|id| !crate::is_canonical_uuid(id)) {
        return Err(invalid("team members must be distinct account IDs"));
    }
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    if !is_manager(&org_role_tx(&mut tx, &org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let updated = sqlx::query("UPDATE cloud_teams SET revision=revision+1 WHERE org_id=? AND team_id=? AND revision=?")
        .bind(&org_id)
        .bind(&team_id)
        .bind(req.expected_revision)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_teams WHERE org_id=? AND team_id=?)")
            .bind(&org_id)
            .bind(&team_id)
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        return Err(if exists {
            ApiError::conflict("TEAM_REVISION_CONFLICT", "team changed; reload it")
        } else {
            ApiError::not_found()
        });
    }
    sqlx::query("DELETE FROM cloud_team_members WHERE org_id=? AND team_id=?")
        .bind(&org_id)
        .bind(&team_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    for member in &ids {
        // The composite foreign key rejects users that are not members of
        // this organization; surface it as a uniform 404.
        let inserted = sqlx::query("INSERT INTO cloud_team_members(org_id,team_id,user_id,added_at) VALUES(?,?,?,?)")
            .bind(&org_id)
            .bind(&team_id)
            .bind(member)
            .bind(cloud::epoch_rfc3339(now))
            .execute(&mut *tx)
            .await;
        if inserted.is_err() {
            return Err(ApiError::not_found());
        }
    }
    reconcile_org_tx(&mut tx, &org_id, now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "team.members_replaced")
            .actor(&user.user_id)
            .detail(format!("team_id={team_id} members={}", ids.len())),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"team_id": team_id, "revision": req.expected_revision + 1, "member_user_ids": ids})))
}

// ---------------------------------------------------------------------------
// Vault attachment and grants
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AttachRequest {
    org_id: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GrantRequest {
    role: String,
    expected_grants_revision: i64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RemoveGrantRequest {
    expected_grants_revision: i64,
}

async fn vault_role_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    user_id: &str,
) -> Result<Option<String>, ApiError> {
    sqlx::query_scalar(
        "SELECT vm.role FROM vaults v JOIN vault_members vm ON vm.vault_id=v.vault_id WHERE v.vault_id=? AND v.state='active' AND vm.user_id=? AND vm.state='active'",
    )
    .bind(vault_id)
    .bind(user_id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)
}

/// Who may manage desired grants: the Vault owner, or an owner/admin of the
/// organization the Vault is attached to. Anyone else gets 404.
async fn grant_manager_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    user_id: &str,
) -> Result<(String, i64, bool), ApiError> {
    if !crate::is_canonical_uuid(vault_id) {
        return Err(ApiError::not_found());
    }
    let attachment: Option<(String, i64)> =
        sqlx::query_as("SELECT org_id,grants_revision FROM cloud_vault_orgs WHERE vault_id=?")
            .bind(vault_id)
            .fetch_optional(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    let vault_owner = vault_role_tx(tx, vault_id, user_id).await?.as_deref() == Some("owner");
    let Some((org_id, revision)) = attachment else {
        return Err(if vault_owner {
            ApiError::conflict("VAULT_NOT_IN_ORGANIZATION", "attach this Vault to an organization first")
        } else {
            ApiError::not_found()
        });
    };
    let org_role: Option<String> = sqlx::query_scalar("SELECT CASE WHEN is_editor THEN 'editor' ELSE role END FROM cloud_org_members WHERE org_id=? AND user_id=?")
        .bind(&org_id)
        .bind(user_id)
        .fetch_optional(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    let org_manager = org_role.as_deref().is_some_and(is_manager);
    if !vault_owner && !org_manager {
        return Err(ApiError::not_found());
    }
    Ok((org_id, revision, vault_owner))
}

pub async fn attach_vault(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
    Json(req): Json<AttachRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let (role, _, _) = crate::require_authenticated_vault_write_tx(&mut tx, &user, &vault_id).await?;
    if role != "owner" {
        return Err(ApiError::forbidden("VAULT_ROLE_REQUIRED", "owner role is required"));
    }
    if !is_manager(&org_role_tx(&mut tx, &req.org_id, &user.user_id).await?) {
        return Err(org_role_required());
    }
    let existing: Option<String> = sqlx::query_scalar("SELECT org_id FROM cloud_vault_orgs WHERE vault_id=?")
        .bind(&vault_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    match existing {
        Some(org) if org == req.org_id => {}
        Some(_) => return Err(ApiError::conflict("VAULT_IN_OTHER_ORGANIZATION", "detach the Vault first")),
        None => {
            sqlx::query("INSERT INTO cloud_vault_orgs(vault_id,org_id,attached_by,attached_at) VALUES(?,?,?,?)")
                .bind(&vault_id)
                .bind(&req.org_id)
                .bind(&user.user_id)
                .bind(cloud::epoch_rfc3339(now))
                .execute(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
            cloud::audit_tx(&mut tx, cloud::AuditEntry::vault(&vault_id, "vault.attached_to_org").actor(&user.user_id).detail(format!("org_id={}", req.org_id)), now).await?;
            cloud::audit_tx(&mut tx, cloud::AuditEntry::org(&req.org_id, "org.vault_attached").actor(&user.user_id).detail(format!("vault_id={vault_id}")), now).await?;
        }
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"vault_id": vault_id, "org_id": req.org_id})))
}

pub async fn detach_vault(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let (role, _, _) = crate::require_authenticated_vault_write_tx(&mut tx, &user, &vault_id).await?;
    if role != "owner" {
        return Err(ApiError::forbidden("VAULT_ROLE_REQUIRED", "owner role is required"));
    }
    let deleted = sqlx::query("DELETE FROM cloud_vault_orgs WHERE vault_id=? RETURNING org_id")
        .bind(&vault_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let Some(row) = deleted else {
        return Err(ApiError::not_found());
    };
    reconcile_vault_tx(&mut tx, &vault_id, now).await?;
    let org_id: String = row.get("org_id");
    cloud::audit_tx(&mut tx, cloud::AuditEntry::vault(&vault_id, "vault.detached_from_org").actor(&user.user_id).detail(format!("org_id={org_id}")), now).await?;
    cloud::audit_tx(&mut tx, cloud::AuditEntry::org(&org_id, "org.vault_detached").actor(&user.user_id).detail(format!("vault_id={vault_id}")), now).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"detached": true})))
}

pub async fn list_grants(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = read_tx(&state, &user).await?;
    let (org_id, revision, vault_owner) = match grant_manager_tx(&mut tx, &vault_id, &user.user_id).await {
        Ok(value) => value,
        Err(error) if error.body.code == "VAULT_NOT_IN_ORGANIZATION" => {
            tx.commit().await.map_err(ApiError::internal)?;
            return Ok(Json(json!({"vault_id": vault_id, "organization": null, "grants": []})));
        }
        Err(error) => return Err(error),
    };
    let org_name: String = sqlx::query_scalar("SELECT name FROM cloud_organizations WHERE org_id=?")
        .bind(&org_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let rows = sqlx::query(
        "SELECT g.principal_type,g.principal_id,g.role,COALESCE(u.username,t.name) AS name FROM cloud_vault_grants g LEFT JOIN users u ON g.principal_type='user' AND u.user_id=g.principal_id LEFT JOIN cloud_teams t ON g.principal_type='team' AND t.team_id=g.principal_id AND t.org_id=g.org_id WHERE g.vault_id=? ORDER BY g.principal_type,name",
    )
    .bind(&vault_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "vault_id": vault_id,
        "organization": {"org_id": org_id, "name": org_name},
        "grants_revision": revision,
        "caller_is_vault_owner": vault_owner,
        "grants": rows.iter().map(|row| json!({
            "principal_type": row.get::<String, _>("principal_type"),
            "principal_id": row.get::<String, _>("principal_id"),
            "role": row.get::<String, _>("role"),
            "name": row.get::<Option<String>, _>("name"),
        })).collect::<Vec<_>>(),
    })))
}

pub async fn set_grant(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, principal_type, principal_id)): Path<(String, String, String)>,
    Json(req): Json<GrantRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if !matches!(req.role.as_str(), "editor" | "viewer") {
        return Err(invalid("grant role must be editor or viewer"));
    }
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    let (org_id, revision, _) = grant_manager_tx(&mut tx, &vault_id, &user.user_id).await?;
    if revision != req.expected_grants_revision {
        return Err(ApiError::conflict("GRANTS_REVISION_CONFLICT", "grants changed; reload them"));
    }
    // The principal must belong to the Vault's organization; a team or user
    // of another organization is indistinguishable from an unknown ID.
    let valid_principal: bool = match principal_type.as_str() {
        "user" => sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_org_members WHERE org_id=? AND user_id=?)")
            .bind(&org_id)
            .bind(&principal_id)
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?,
        "team" => sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_teams WHERE org_id=? AND team_id=?)")
            .bind(&org_id)
            .bind(&principal_id)
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?,
        _ => false,
    };
    if !valid_principal {
        return Err(ApiError::not_found());
    }
    let owner: String = sqlx::query_scalar("SELECT owner_user_id FROM vaults WHERE vault_id=?")
        .bind(&vault_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if principal_type == "user" && principal_id == owner {
        return Err(invalid("the Vault owner already has full access"));
    }
    sqlx::query(
        "INSERT INTO cloud_vault_grants(vault_id,org_id,principal_type,principal_id,role,granted_by,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?) \
         ON CONFLICT(vault_id,principal_type,principal_id) DO UPDATE SET role=excluded.role,granted_by=excluded.granted_by,updated_at=excluded.updated_at",
    )
    .bind(&vault_id)
    .bind(&org_id)
    .bind(&principal_type)
    .bind(&principal_id)
    .bind(&req.role)
    .bind(&user.user_id)
    .bind(cloud::epoch_rfc3339(now))
    .bind(cloud::epoch_rfc3339(now))
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    sqlx::query("UPDATE cloud_vault_orgs SET grants_revision=grants_revision+1 WHERE vault_id=?")
        .bind(&vault_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    reconcile_vault_tx(&mut tx, &vault_id, now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::vault(&vault_id, "vault.grant_set")
            .actor(&user.user_id)
            .detail(format!("principal={principal_type}:{principal_id} role={}", req.role)),
        now,
    )
    .await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "org.grant_set")
            .actor(&user.user_id)
            .detail(format!("principal={principal_type}:{principal_id} role={} vault_id={vault_id}", req.role)),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"grants_revision": revision + 1, "key_distribution": "pending_owner_confirmation"})))
}

pub async fn remove_grant(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, principal_type, principal_id)): Path<(String, String, String)>,
    Json(req): Json<RemoveGrantRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = write_tx(&state, &user).await?;
    let (org_id, revision, _) = grant_manager_tx(&mut tx, &vault_id, &user.user_id).await?;
    if revision != req.expected_grants_revision {
        return Err(ApiError::conflict("GRANTS_REVISION_CONFLICT", "grants changed; reload them"));
    }
    let deleted = sqlx::query("DELETE FROM cloud_vault_grants WHERE vault_id=? AND principal_type=? AND principal_id=?")
        .bind(&vault_id)
        .bind(&principal_type)
        .bind(&principal_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if deleted.rows_affected() != 1 {
        return Err(ApiError::not_found());
    }
    sqlx::query("UPDATE cloud_vault_orgs SET grants_revision=grants_revision+1 WHERE vault_id=?")
        .bind(&vault_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    reconcile_vault_tx(&mut tx, &vault_id, now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::vault(&vault_id, "vault.grant_removed")
            .actor(&user.user_id)
            .detail(format!("principal={principal_type}:{principal_id}")),
        now,
    )
    .await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "org.grant_removed")
            .actor(&user.user_id)
            .detail(format!("principal={principal_type}:{principal_id} vault_id={vault_id}")),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"grants_revision": revision + 1})))
}

// ---------------------------------------------------------------------------
// Key distribution
// ---------------------------------------------------------------------------

struct PendingAddition {
    user_id: String,
    username: String,
    role: String,
    via: Vec<String>,
    status: &'static str,
    admin_visible: bool,
}

/// Desired members of a Vault whose key or signed role does not match yet.
/// Shared by key-distribution and key-status so both report the same states.
async fn pending_additions_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    now: i64,
) -> Result<Vec<PendingAddition>, ApiError> {
    let desired = desired_members_tx(tx, vault_id).await?;
    let members: std::collections::HashMap<String, (String, String)> = sqlx::query_as::<_, (String, String, String)>(
        "SELECT user_id,role,state FROM vault_members WHERE vault_id=?",
    )
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?
    .into_iter()
    .map(|(id, role, state)| (id, (role, state)))
    .collect();
    let mut additions = Vec::new();
    for (user_id, (role, via)) in desired {
        // Credential visibility: the owner's client warns before delivering a
        // key to an `admin_visible` account, because administrators can then
        // read the whole Vault.
        let account: Option<(String, String)> = sqlx::query_as(
            "SELECT username,credential_visibility FROM users WHERE user_id=? AND status='active'",
        )
        .bind(&user_id)
        .fetch_optional(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
        let Some((username, credential_visibility)) = account else {
            continue;
        };
        let current = members.get(&user_id);
        let mut status = match current.map(|(_, state)| state.as_str()) {
            Some("active") => {
                if current.is_some_and(|(r, _)| r != &role && r != "owner") {
                    "role_differs"
                } else {
                    continue;
                }
            }
            Some("invited") => {
                let delivered: bool = sqlx::query_scalar(
                    "SELECT EXISTS(SELECT 1 FROM cloud_key_deliveries d JOIN invitations i ON i.invitation_id=d.invitation_id WHERE d.vault_id=? AND d.recipient_user_id=? AND i.accepted_at IS NULL AND d.expires_epoch>?)",
                )
                .bind(vault_id)
                .bind(&user_id)
                .bind(now)
                .fetch_one(&mut **tx)
                .await
                .map_err(ApiError::internal)?;
                if delivered { "waiting_for_recipient" } else { "waiting_for_owner" }
            }
            _ => "waiting_for_owner",
        };
        if status == "waiting_for_owner" {
            let has_card: bool = sqlx::query_scalar(
                "SELECT EXISTS(SELECT 1 FROM cloud_device_cards c JOIN devices d ON d.device_id=c.device_id WHERE c.user_id=? AND d.status='active')",
            )
            .bind(&user_id)
            .fetch_one(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
            if !has_card {
                status = "waiting_for_device";
            }
        }
        additions.push(PendingAddition {
            user_id,
            username,
            role,
            via,
            status,
            admin_visible: credential_visibility == "admin_visible",
        });
    }
    Ok(additions)
}

/// Grant-derived members no longer covered by any grant, with their state.
async fn pending_removals_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
) -> Result<Vec<(String, String)>, ApiError> {
    let desired = desired_members_tx(tx, vault_id).await?;
    let sourced: Vec<(String, String)> = sqlx::query_as(
        "SELECT s.user_id,vm.state FROM cloud_vault_member_sources s JOIN vault_members vm ON vm.vault_id=s.vault_id AND vm.user_id=s.user_id WHERE s.vault_id=? AND vm.state IN ('active','invited')",
    )
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    Ok(sourced.into_iter().filter(|(user_id, _)| !desired.contains_key(user_id)).collect())
}

/// For the Vault owner only: who is desired but has no key yet, with their
/// published self-signed device cards, and which grant-derived members are
/// no longer covered (their removal requires the owner's key rotation).
pub async fn key_distribution(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = read_tx(&state, &user).await?;
    match crate::share_gateway::require_owner_read_tx(&mut tx, &user.user_id, &vault_id).await {
        Err(error)
            if error.body.code == "VAULT_ROLE_REQUIRED"
                && crate::vault_managers::is_manager(
                    &mut *tx,
                    &vault_id,
                    &user.user_id,
                    Some(&user.device_id),
                )
                .await? => {}
        other => other?,
    }
    let mut additions = Vec::new();
    for addition in pending_additions_tx(&mut tx, &vault_id, now).await? {
        let cards = sqlx::query(
            "SELECT c.device_id,c.card_json,c.published_at FROM cloud_device_cards c JOIN devices d ON d.device_id=c.device_id WHERE c.user_id=? AND d.status='active' ORDER BY c.published_at",
        )
        .bind(&addition.user_id)
        .fetch_all(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        additions.push(json!({
            "user_id": addition.user_id,
            "username": addition.username,
            "desired_role": addition.role,
            "via": addition.via,
            "status": addition.status,
            "admin_visible": addition.admin_visible,
            "device_cards": cards.iter().map(|card| json!({
                "device_id": card.get::<String, _>("device_id"),
                "card": serde_json::from_str::<Value>(&card.get::<String, _>("card_json")).unwrap_or(Value::Null),
                "published_at": card.get::<String, _>("published_at"),
            })).collect::<Vec<_>>(),
        }));
    }
    let mut removals = Vec::new();
    for (user_id, member_state) in pending_removals_tx(&mut tx, &vault_id).await? {
        let username: Option<String> = sqlx::query_scalar("SELECT username FROM users WHERE user_id=?")
            .bind(&user_id)
            .fetch_optional(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        removals.push(json!({
            "user_id": user_id,
            "username": username,
            "state": member_state,
            // Access is already blocked by the server; the key-holder still
            // has to rotate the Vault key to remove the member cryptographically.
            "server_access": "blocked",
        }));
    }
    let downgrades: Vec<(String, Option<String>)> = sqlx::query_as(
        "SELECT r.user_id,u.username FROM cloud_member_restrictions r JOIN vault_members vm ON vm.vault_id=r.vault_id AND vm.user_id=r.user_id LEFT JOIN users u ON u.user_id=r.user_id WHERE r.vault_id=? AND r.max_role='viewer' AND vm.role='editor' AND vm.state='active'",
    )
    .bind(&vault_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    let rotation_required = !removals.is_empty();
    Ok(Json(json!({
        "vault_id": vault_id,
        "pending_additions": additions,
        "pending_removals": removals,
        "restricted_to_viewer": downgrades.iter().map(|(id, name)| json!({"user_id": id, "username": name})).collect::<Vec<_>>(),
        "rotation_required": rotation_required,
    })))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DeliveryRequest {
    invitation_id: String,
    recipient_device_id: String,
    sealed_token: String,
}

/// Records a Vault invitation token that the owner's client sealed to the
/// recipient device. Only for grantees; direct invitations stay out-of-band.
pub async fn create_delivery(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
    Json(req): Json<DeliveryRequest>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    if req.sealed_token.is_empty()
        || req.sealed_token.len() > MAX_SEALED_TOKEN_CHARS
        || !req.sealed_token.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    {
        return Err(invalid("sealed_token must be bounded base64url"));
    }
    let now = cloud::now_epoch();
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let (role, _, _) = crate::require_authenticated_vault_write_tx(&mut tx, &user, &vault_id).await?;
    crate::vault_managers::require_owner_or_manager(&mut *tx, &role, &vault_id, &user).await?;
    let invitation = sqlx::query(
        "SELECT recipient_user_id,recipient_device_id,created_by,expires_at,accepted_at FROM invitations WHERE invitation_id=? AND vault_id=?",
    )
    .bind(&req.invitation_id)
    .bind(&vault_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(ApiError::not_found)?;
    let recipient_user: Option<String> = invitation.get("recipient_user_id");
    let recipient_device: Option<String> = invitation.get("recipient_device_id");
    let created_by: String = invitation.get("created_by");
    let accepted: Option<String> = invitation.get("accepted_at");
    let expires = cloud::parse_rfc3339_epoch(&invitation.get::<String, _>("expires_at")).unwrap_or(0);
    if recipient_device.as_deref() != Some(req.recipient_device_id.as_str())
        || created_by != user.user_id
        || accepted.is_some()
        || expires <= now
    {
        return Err(ApiError::not_found());
    }
    let recipient_user = recipient_user.ok_or_else(ApiError::not_found)?;
    if !desired_members_tx(&mut tx, &vault_id).await?.contains_key(&recipient_user) {
        return Err(ApiError::forbidden(
            "GRANT_REQUIRED",
            "key deliveries are only for members with an organization grant",
        ));
    }
    let delivery_id = uuid::Uuid::new_v4().to_string();
    sqlx::query(
        "INSERT INTO cloud_key_deliveries(delivery_id,vault_id,invitation_id,recipient_user_id,recipient_device_id,sealed_token,created_by,created_epoch,expires_epoch) VALUES(?,?,?,?,?,?,?,?,?)",
    )
    .bind(&delivery_id)
    .bind(&vault_id)
    .bind(&req.invitation_id)
    .bind(&recipient_user)
    .bind(&req.recipient_device_id)
    .bind(&req.sealed_token)
    .bind(&user.user_id)
    .bind(now)
    .bind(expires)
    .execute(&mut *tx)
    .await
    .map_err(|_| ApiError::conflict("DELIVERY_EXISTS", "this invitation was already delivered"))?;
    sqlx::query("INSERT OR IGNORE INTO cloud_vault_member_sources(vault_id,user_id,created_epoch) VALUES(?,?,?)")
        .bind(&vault_id)
        .bind(&recipient_user)
        .bind(now)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    reconcile_vault_tx(&mut tx, &vault_id, now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::vault(&vault_id, "vault.key_delivery_created")
            .actor(&user.user_id)
            .detail(format!("recipient_user_id={recipient_user} recipient_device_id={}", req.recipient_device_id)),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok((StatusCode::CREATED, Json(json!({"delivery_id": delivery_id}))))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DeviceCardRequest {
    card: Value,
}

/// Publishes the caller device's own signed share card (public keys only).
pub async fn publish_device_card(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<DeviceCardRequest>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let card = &req.card;
    let invalid_card = || ApiError::invalid_envelope("device card is invalid");
    if card.get("format").and_then(Value::as_str) != Some("atermius-vault-share-request-v1")
        || card.get("account_id").and_then(Value::as_str) != Some(user.user_id.as_str())
        || card.get("instance_id").and_then(Value::as_str) != Some(state.instance.instance_id.as_str())
    {
        return Err(invalid_card());
    }
    let device: crate::auth::DeviceInput =
        serde_json::from_value(card.get("device").cloned().ok_or_else(invalid_card)?).map_err(|_| invalid_card())?;
    if device.device_id != user.device_id {
        return Err(invalid_card());
    }
    let registered: Option<(String, String)> = sqlx::query_as(
        "SELECT signing_public_key,encryption_public_key FROM devices WHERE device_id=? AND user_id=? AND status='active'",
    )
    .bind(&user.device_id)
    .bind(&user.user_id)
    .fetch_optional(&state.db)
    .await
    .map_err(ApiError::internal)?;
    let Some((signing, encryption)) = registered else {
        return Err(ApiError::forbidden("DEVICE_REVOKED", "device is not active"));
    };
    if device.signing_public_key != signing || device.encryption_public_key != encryption {
        return Err(invalid_card());
    }
    crate::auth::validate_device(&device, &user.user_id, &signing)?;
    let text = serde_json::to_string(card).map_err(ApiError::internal)?;
    if text.len() > 8192 {
        return Err(invalid_card());
    }
    let mut tx = write_tx(&state, &user).await?;
    sqlx::query(
        "INSERT INTO cloud_device_cards(device_id,user_id,card_json,published_at) VALUES(?,?,?,?) ON CONFLICT(device_id) DO UPDATE SET card_json=excluded.card_json,published_at=excluded.published_at",
    )
    .bind(&user.device_id)
    .bind(&user.user_id)
    .bind(&text)
    .bind(crate::now_rfc3339())
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"published": true})))
}

/// Unopened, unexpired deliveries for one account device (binds: user,
/// device, now).
macro_rules! open_deliveries {
    () => {
        "FROM cloud_key_deliveries d JOIN invitations i ON i.invitation_id=d.invitation_id JOIN users u ON u.user_id=d.created_by WHERE d.recipient_user_id=? AND d.recipient_device_id=? AND d.opened_epoch IS NULL AND d.expires_epoch>? AND i.accepted_at IS NULL"
    };
}

/// Cheap summary that clients poll: whether there is key work to do.
pub async fn key_status(State(state): State<AppState>, headers: HeaderMap) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = read_tx(&state, &user).await?;
    let in_organization: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_org_members WHERE user_id=?)")
        .bind(&user.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let pending_deliveries: i64 = sqlx::query_scalar(concat!("SELECT COUNT(*) ", open_deliveries!()))
        .bind(&user.user_id)
        .bind(&user.device_id)
        .bind(now)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    // Only Vaults with an attachment or grant-derived members can need anything
    // from their owner or a manager.
    let vaults: Vec<String> = sqlx::query_scalar(
        "SELECT v.vault_id FROM vault_members vm JOIN vaults v ON v.vault_id=vm.vault_id WHERE vm.user_id=? AND (vm.role='owner' OR vm.manager=1) AND vm.state='active' AND v.state='active' \
         AND (EXISTS(SELECT 1 FROM cloud_vault_orgs o WHERE o.vault_id=v.vault_id) OR EXISTS(SELECT 1 FROM cloud_vault_member_sources s WHERE s.vault_id=v.vault_id)) ORDER BY v.vault_id",
    )
    .bind(&user.user_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let mut owner_actions = Vec::new();
    for vault_id in vaults {
        // A manager whose authority lapsed is not asked for anything.
        let owned: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM vaults WHERE vault_id=? AND owner_user_id=?)",
        )
        .bind(&vault_id)
        .bind(&user.user_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if !owned
            && !crate::vault_managers::is_manager(
                &mut *tx,
                &vault_id,
                &user.user_id,
                Some(&user.device_id),
            )
            .await?
        {
            continue;
        }
        let waiting = pending_additions_tx(&mut tx, &vault_id, now)
            .await?
            .iter()
            .filter(|addition| addition.status == "waiting_for_owner")
            .count();
        let removals = pending_removals_tx(&mut tx, &vault_id).await?.len();
        if waiting > 0 || removals > 0 {
            owner_actions.push(json!({
                "vault_id": vault_id,
                "waiting_for_owner": waiting,
                "pending_removals": removals,
            }));
        }
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "in_organization": in_organization,
        "pending_deliveries": pending_deliveries,
        "owner_actions": owner_actions,
    })))
}

pub async fn my_deliveries(State(state): State<AppState>, headers: HeaderMap) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = read_tx(&state, &user).await?;
    let rows = sqlx::query(concat!(
        "SELECT d.delivery_id,d.vault_id,d.invitation_id,d.sealed_token,d.expires_epoch,u.username AS owner ",
        open_deliveries!(),
        " ORDER BY d.created_epoch"
    ))
    .bind(&user.user_id)
    .bind(&user.device_id)
    .bind(now)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"deliveries": rows.iter().map(|row| json!({
        "delivery_id": row.get::<String, _>("delivery_id"),
        "vault_id": row.get::<String, _>("vault_id"),
        "invitation_id": row.get::<String, _>("invitation_id"),
        "sealed_token": row.get::<String, _>("sealed_token"),
        "owner_username": row.get::<String, _>("owner"),
        "expires_at": cloud::epoch_rfc3339(row.get("expires_epoch")),
    })).collect::<Vec<_>>()})))
}

pub async fn mark_delivery_opened(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(delivery_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = write_tx(&state, &user).await?;
    let updated = sqlx::query(
        "UPDATE cloud_key_deliveries SET opened_epoch=?,sealed_token='' WHERE delivery_id=? AND recipient_user_id=? AND recipient_device_id=?",
    )
    .bind(cloud::now_epoch())
    .bind(&delivery_id)
    .bind(&user.user_id)
    .bind(&user.device_id)
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::not_found());
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"opened": true})))
}

/// The Vault owner deliberately keeps a grant-derived member as a direct
/// member: provenance is dropped and any server restriction lifted.
pub async fn make_direct(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path((vault_id, member_id)): Path<(String, String)>,
) -> Result<Json<Value>, ApiError> {
    require_ready(&state)?;
    let user = crate::current_user(&state, &headers).await?;
    let now = cloud::now_epoch();
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let (role, _, _) = crate::require_authenticated_vault_write_tx(&mut tx, &user, &vault_id).await?;
    if role != "owner" {
        return Err(ApiError::forbidden("VAULT_ROLE_REQUIRED", "owner role is required"));
    }
    let deleted = sqlx::query("DELETE FROM cloud_vault_member_sources WHERE vault_id=? AND user_id=?")
        .bind(&vault_id)
        .bind(&member_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if deleted.rows_affected() != 1 {
        return Err(ApiError::not_found());
    }
    sqlx::query("DELETE FROM cloud_member_restrictions WHERE vault_id=? AND user_id=?")
        .bind(&vault_id)
        .bind(&member_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::vault(&vault_id, "vault.member_made_direct")
            .actor(&user.user_id)
            .detail(format!("user_id={member_id}")),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"direct": true})))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn organization_names_are_normalized_and_bounded() {
        assert_eq!(normalize_name("  Ｏps Team ").unwrap(), ("Ops Team".into(), "ops team".into()));
        assert!(normalize_name("").is_err());
        assert!(normalize_name(&"x".repeat(81)).is_err());
        assert!(normalize_name("bad\u{7}name").is_err());
    }
}
