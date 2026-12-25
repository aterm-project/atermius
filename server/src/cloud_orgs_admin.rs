//! Instance administration of organizations: membership and ownership. Nothing here grants a Vault key.
use axum::{
    Extension, Json,
    extract::{ConnectInfo, Path, Query, State},
    http::HeaderMap,
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, Sqlite, Transaction, sqlite::SqliteRow};
use std::net::SocketAddr;

use crate::{
    ApiError, AppState,
    admin::parse_page_number,
    auth, cloud, cloud_orgs,
    instance_roles::{
        self, InstanceCapability, require_instance_capability_read_tx, require_instance_capability_write_tx,
    },
};

#[derive(Deserialize)]
pub struct OrganizationListQuery {
    limit: Option<String>,
    offset: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OwnerRequest {
    user_id: String,
    #[serde(default)]
    login_verifier: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RemoveMemberRequest {
    #[serde(default)]
    detach_vaults: bool,
    #[serde(default)]
    login_verifier: Option<String>,
}

macro_rules! organization_select {
    ($suffix:literal) => {
        concat!(
            "SELECT o.org_id,o.name,o.created_at,\
             (SELECT COUNT(*) FROM cloud_org_members m WHERE m.org_id=o.org_id) AS member_count,\
             (SELECT COUNT(*) FROM cloud_teams t WHERE t.org_id=o.org_id) AS team_count,\
             (SELECT COUNT(*) FROM cloud_vault_orgs v WHERE v.org_id=o.org_id) AS vault_count,\
             (SELECT COUNT(*) FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id \
              WHERE m.org_id=o.org_id AND m.role='owner' AND u.status='active') AS active_owner_count \
             FROM cloud_organizations o ",
            $suffix
        )
    };
}

async fn organization_json(tx: &mut Transaction<'_, Sqlite>, row: &SqliteRow) -> Result<Value, ApiError> {
    let org_id: String = row.get("org_id");
    let owners: Vec<String> = sqlx::query_scalar(
        "SELECT u.username FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id WHERE m.org_id=? AND m.role='owner' ORDER BY m.joined_at,u.username LIMIT 5",
    )
    .bind(&org_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    Ok(json!({
        "org_id": org_id,
        "name": row.get::<String, _>("name"),
        "created_at": row.get::<String, _>("created_at"),
        "member_count": row.get::<i64, _>("member_count"),
        "team_count": row.get::<i64, _>("team_count"),
        "vault_count": row.get::<i64, _>("vault_count"),
        "active_owner_count": row.get::<i64, _>("active_owner_count"),
        "owner_usernames": owners,
    }))
}

pub async fn list_organizations(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<OrganizationListQuery>,
) -> Result<Json<Value>, ApiError> {
    cloud_orgs::require_ready(&state)?;
    let user = auth::authenticate(&state, &headers).await?;
    let limit = parse_page_number(query.limit.as_deref(), 50, 1, 100, "INVALID_LIMIT")?;
    let offset = parse_page_number(query.offset.as_deref(), 0, 0, 1_000_000, "INVALID_OFFSET")?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, InstanceCapability::OrganizationsRead).await?;
    let total: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM cloud_organizations")
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let rows = sqlx::query(organization_select!("ORDER BY o.name_key LIMIT ? OFFSET ?"))
        .bind(i64::from(limit))
        .bind(i64::from(offset))
        .fetch_all(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    let mut organizations = Vec::with_capacity(rows.len());
    for row in &rows {
        organizations.push(organization_json(&mut tx, row).await?);
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "organizations": organizations,
        "total": total,
        "limit": limit,
        "offset": offset,
    })))
}

pub async fn get_organization(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(org_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    cloud_orgs::require_ready(&state)?;
    let user = auth::authenticate(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, InstanceCapability::OrganizationsRead).await?;
    let row = sqlx::query(organization_select!("WHERE o.org_id=?"))
        .bind(&org_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(ApiError::internal)?
        .ok_or_else(ApiError::not_found)?;
    let mut organization = organization_json(&mut tx, &row).await?;
    let members = sqlx::query(
        "SELECT m.user_id,u.username,CASE WHEN m.is_editor THEN 'editor' ELSE m.role END AS role,u.status,m.joined_at FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id WHERE m.org_id=? ORDER BY CASE m.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 ELSE 2 END,u.username",
    )
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let teams = sqlx::query(
        "SELECT t.team_id,t.name,(SELECT COUNT(*) FROM cloud_team_members m WHERE m.team_id=t.team_id) AS member_count FROM cloud_teams t WHERE t.org_id=? ORDER BY t.name_key",
    )
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let memberships: Vec<(String, String)> = sqlx::query_as(
        "SELECT user_id,team_id FROM cloud_team_members WHERE org_id=? ORDER BY user_id,team_id",
    )
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let mut teams_by_user = std::collections::HashMap::<String, Vec<String>>::new();
    for (user_id, team_id) in memberships {
        teams_by_user.entry(user_id).or_default().push(team_id);
    }
    let vaults = sqlx::query(
        "SELECT vo.vault_id,u.username AS owner_username FROM cloud_vault_orgs vo JOIN vaults v ON v.vault_id=vo.vault_id JOIN users u ON u.user_id=v.owner_user_id WHERE vo.org_id=? ORDER BY vo.attached_at",
    )
    .bind(&org_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    organization["organization_roles_v1"] = json!(true);
    organization["members"] = members
        .iter()
        .map(|row| {
            json!({
                "user_id": row.get::<String, _>("user_id"),
                "username": row.get::<String, _>("username"),
                "role": row.get::<String, _>("role"),
                "status": row.get::<String, _>("status"),
                "joined_at": row.get::<String, _>("joined_at"),
                "team_ids": teams_by_user.remove(row.get::<&str, _>("user_id")).unwrap_or_default(),
            })
        })
        .collect();
    organization["teams"] = teams
        .iter()
        .map(|row| {
            json!({
                "team_id": row.get::<String, _>("team_id"),
                "name": row.get::<String, _>("name"),
                "member_count": row.get::<i64, _>("member_count"),
            })
        })
        .collect();
    organization["vaults"] = vaults
        .iter()
        .map(|row| {
            json!({
                "vault_id": row.get::<String, _>("vault_id"),
                "owner_username": row.get::<String, _>("owner_username"),
            })
        })
        .collect();
    Ok(Json(organization))
}

/// Makes an active member, or the calling administrator, an owner.
pub async fn set_organization_owner(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<SocketAddr>>>,
    Path(org_id): Path<String>,
    Json(req): Json<OwnerRequest>,
) -> Result<Json<Value>, ApiError> {
    cloud_orgs::require_ready(&state)?;
    let user = auth::authenticate(&state, &headers).await?;
    let now = cloud::now_epoch();
    instance_roles::precheck_instance_capability(&state, &user.user_id, InstanceCapability::OrganizationsWrite).await?;
    let step = instance_roles::step_up(
        &state,
        &user,
        req.login_verifier.as_deref(),
        instance_roles::peer_address(peer),
    )
    .await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, InstanceCapability::OrganizationsWrite).await?;
    step.confirm_unless_root_tx(&mut tx, &user.user_id, actor).await?;
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_organizations WHERE org_id=?)")
        .bind(&org_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if !exists {
        return Err(ApiError::not_found());
    }
    let member: Option<String> = sqlx::query_scalar(
        "SELECT u.status FROM cloud_org_members m JOIN users u ON u.user_id=m.user_id WHERE m.org_id=? AND m.user_id=?",
    )
    .bind(&org_id)
    .bind(&req.user_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    match member.as_deref() {
        Some("active") => {
            sqlx::query("UPDATE cloud_org_members SET role='owner',is_editor=0 WHERE org_id=? AND user_id=?")
                .bind(&org_id)
                .bind(&req.user_id)
                .execute(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
            cloud_orgs::bump_org_membership_tx(&mut tx, &org_id).await?;
        }
        None if req.user_id == user.user_id => {
            sqlx::query("INSERT INTO cloud_org_members(org_id,user_id,role,joined_at) VALUES(?,?,'owner',?)")
                .bind(&org_id)
                .bind(&req.user_id)
                .bind(cloud::epoch_rfc3339(now))
                .execute(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
            cloud_orgs::bump_org_membership_tx(&mut tx, &org_id).await?;
            cloud_orgs::reconcile_org_tx(&mut tx, &org_id, now).await?;
        }
        _ => {
            return Err(ApiError::conflict(
                "ORG_MEMBER_REQUIRED",
                "choose an active member of the organization or yourself",
            ));
        }
    }
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "org.owner_set_by_admin")
            .actor(&user.user_id)
            .detail(format!("user_id={} role=owner", req.user_id)),
        now,
    )
    .await?;
    crate::audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "instance.organization_owner_set",
        "organization",
        Some(&org_id),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"org_id": org_id, "user_id": req.user_id, "role": "owner"})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AddMemberRequest {
    team_ids: Vec<String>,
    role: Option<String>,
    expected_role: Option<String>,
    login_verifier: Option<String>,
}

/// Additive even for an existing owner. Never replace a team's roster from
/// a potentially stale copy of the organization details.
pub async fn add_organization_member(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<SocketAddr>>>,
    Path((org_id, member_id)): Path<(String, String)>,
    Json(mut req): Json<AddMemberRequest>,
) -> Result<Json<Value>, ApiError> {
    cloud_orgs::require_ready(&state)?;
    let user = auth::authenticate(&state, &headers).await?;
    instance_roles::precheck_instance_capability(&state, &user.user_id, InstanceCapability::OrganizationsWrite).await?;
    req.team_ids.sort_unstable();
    if req.team_ids.len() > cloud_orgs::MAX_TEAMS_PER_ORG as usize
        || req.team_ids.iter().any(|id| !crate::is_canonical_uuid(id))
        || req.team_ids.windows(2).any(|pair| pair[0] == pair[1])
    {
        return Err(cloud_orgs::invalid("expected distinct team IDs"));
    }
    let step = instance_roles::step_up(
        &state,
        &user,
        req.login_verifier.as_deref(),
        instance_roles::peer_address(peer),
    )
    .await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, InstanceCapability::OrganizationsWrite).await?;
    step.confirm_unless_root_tx(&mut tx, &user.user_id, actor).await?;
    let role: Option<String> = sqlx::query_scalar::<_, Option<String>>(
        "SELECT CASE WHEN m.is_editor THEN 'editor' ELSE m.role END FROM cloud_organizations o JOIN users u ON u.user_id=? AND u.status='active' \
         LEFT JOIN cloud_org_members m ON m.org_id=o.org_id AND m.user_id=u.user_id WHERE o.org_id=?",
    )
    .bind(&member_id)
    .bind(&org_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(ApiError::not_found)?;
    instance_roles::require_unprotected_target_tx(&mut tx, &state, actor, &member_id).await?;
    let now = cloud::now_epoch();
    let timestamp = cloud::epoch_rfc3339(now);
    let requested = req.role.as_deref().unwrap_or("member");
    cloud_orgs::stored_org_role(requested)?;
    let change_role = req.expected_role.is_some();
    if change_role && (req.expected_role != role || req.role.is_none() || role.as_deref() == Some("owner")) {
        return Err(ApiError::conflict("ORG_MEMBER_REQUIRED", "membership changed; reload the organization"));
    }
    if role.is_none() {
        let (members, orgs): (i64, i64) = sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM cloud_org_members WHERE org_id=?), \
                    (SELECT COUNT(*) FROM cloud_org_members WHERE user_id=?)",
        )
        .bind(&org_id)
        .bind(&member_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if members >= cloud_orgs::MAX_ORG_MEMBERS {
            return Err(ApiError::conflict("ORG_MEMBER_LIMIT", "organization member limit reached"));
        }
        if orgs >= cloud_orgs::MAX_ORGS_PER_USER {
            return Err(ApiError::conflict("ORG_LIMIT", "too many organizations"));
        }
        sqlx::query("INSERT INTO cloud_org_members(org_id,user_id,role,joined_at) VALUES(?,?,'member',?)")
            .bind(&org_id)
            .bind(&member_id)
            .bind(&timestamp)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    }
    if role.is_none() || change_role {
        cloud_orgs::apply_org_role_tx(&mut tx, &org_id, &member_id, requested, &user.user_id, now).await?;
    }
    let mut added = Vec::new();
    for team_id in &req.team_ids {
        let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM cloud_teams WHERE org_id=? AND team_id=?)")
            .bind(&org_id)
            .bind(team_id)
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        if !exists {
            return Err(ApiError::not_found());
        }
        let result = sqlx::query(
            "INSERT INTO cloud_team_members(org_id,team_id,user_id,added_at) VALUES(?,?,?,?) \
             ON CONFLICT(team_id,user_id) DO NOTHING",
        )
        .bind(&org_id)
        .bind(team_id)
        .bind(&member_id)
        .bind(&timestamp)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if result.rows_affected() == 1 {
            sqlx::query("UPDATE cloud_teams SET revision=revision+1 WHERE org_id=? AND team_id=?")
                .bind(&org_id)
                .bind(team_id)
                .execute(&mut *tx)
                .await
                .map_err(ApiError::internal)?;
            added.push(team_id.as_str());
        }
    }
    if role.is_none() || change_role || !added.is_empty() {
        cloud_orgs::bump_org_membership_tx(&mut tx, &org_id).await?;
        cloud_orgs::reconcile_org_tx(&mut tx, &org_id, now).await?;
        cloud::audit_tx(
            &mut tx,
            cloud::AuditEntry::org(&org_id, if change_role { "org.member_role_changed" } else { "org.membership_added" })
                .actor(&user.user_id)
                .detail(format!("user_id={member_id} joined={} team_ids={} role={requested}", role.is_none(), added.join(","))),
            now,
        )
        .await?;
        crate::audit::record_instance_admin_event_tx(
            &mut tx,
            &state,
            &user.user_id,
            &user.device_id,
            if change_role { "instance.organization_member_role_changed" } else { "instance.organization_membership_added" },
            "organization",
            Some(&org_id),
            now,
        )
        .await?;
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "org_id": org_id, "user_id": member_id, "role": if change_role { requested } else { role.as_deref().unwrap_or(requested) }, "added_team_ids": added,
    })))
}

/// Removes a member of any organization. The Vaults they own leave the
/// organization with them, so that has to be asked for.
pub async fn remove_organization_member(
    State(state): State<AppState>,
    headers: HeaderMap,
    peer: Option<Extension<ConnectInfo<SocketAddr>>>,
    Path((org_id, member_id)): Path<(String, String)>,
    Json(req): Json<RemoveMemberRequest>,
) -> Result<Json<Value>, ApiError> {
    cloud_orgs::require_ready(&state)?;
    let user = auth::authenticate(&state, &headers).await?;
    let now = cloud::now_epoch();
    instance_roles::precheck_instance_capability(&state, &user.user_id, InstanceCapability::OrganizationsWrite).await?;
    let step = instance_roles::step_up(
        &state,
        &user,
        req.login_verifier.as_deref(),
        instance_roles::peer_address(peer),
    )
    .await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let actor =
        require_instance_capability_write_tx(&mut tx, &state, &user, InstanceCapability::OrganizationsWrite).await?;
    step.confirm_unless_root_tx(&mut tx, &user.user_id, actor).await?;
    let role: String = sqlx::query_scalar("SELECT role FROM cloud_org_members WHERE org_id=? AND user_id=?")
        .bind(&org_id)
        .bind(&member_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(ApiError::internal)?
        .ok_or_else(ApiError::not_found)?;
    instance_roles::require_unprotected_target_tx(&mut tx, &state, actor, &member_id).await?;
    if role == "owner" {
        cloud_orgs::require_other_active_owner_tx(&mut tx, &org_id, &member_id).await?;
    }
    if !req.detach_vaults {
        cloud_orgs::require_owns_no_attached_vault_tx(&mut tx, &org_id, &member_id).await?;
    }
    cloud_orgs::drop_member_tx(&mut tx, &org_id, &member_id, Some(&user.user_id), now).await?;
    cloud::audit_tx(
        &mut tx,
        cloud::AuditEntry::org(&org_id, "org.member_removed")
            .actor(&user.user_id)
            .detail(format!("user_id={member_id}")),
        now,
    )
    .await?;
    crate::audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "instance.organization_member_removed",
        "organization",
        Some(&org_id),
        now,
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"removed": true})))
}

/// What is left to do before and after removing one person, read from the
/// current state so the steps can be resumed at any time.
pub async fn account_offboarding(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(user_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    if state.pg_sync_pool.is_some() {
        return Err(ApiError::not_found());
    }
    let user = auth::authenticate(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, InstanceCapability::AccountsRead).await?;
    let account = sqlx::query(
        "SELECT u.username,u.status,\
         (SELECT COUNT(*) FROM devices d WHERE d.user_id=u.user_id AND d.status='active') AS active_devices,\
         (SELECT COUNT(*) FROM sessions s WHERE s.user_id=u.user_id AND s.revoked_at IS NULL AND s.refresh_expires_at>? \
          AND u.status='active' AND EXISTS(SELECT 1 FROM devices sd WHERE sd.device_id=s.device_id AND sd.status='active')) AS active_sessions \
         FROM users u WHERE u.user_id=?",
    )
    .bind(crate::now_rfc3339())
    .bind(&user_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(ApiError::not_found)?;
    let mut response = cloud_orgs::offboarding_tx(&mut tx, &user_id, None).await?;
    // Given by hand, not through an organization, so leaving one changes nothing.
    let direct = sqlx::query(
        "SELECT v.vault_id,o.username AS owner_username,vm.role FROM vault_members vm \
         JOIN vaults v ON v.vault_id=vm.vault_id AND v.state='active' AND v.owner_user_id<>vm.user_id \
         JOIN users o ON o.user_id=v.owner_user_id \
         WHERE vm.user_id=? AND vm.state='active' AND NOT EXISTS(SELECT 1 FROM cloud_vault_member_sources s \
           WHERE s.vault_id=vm.vault_id AND s.user_id=vm.user_id) \
         ORDER BY o.username,v.vault_id",
    )
    .bind(&user_id)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    response["account"] = json!({
        "user_id": user_id,
        "username": account.get::<String, _>("username"),
        "status": account.get::<String, _>("status"),
        "active_sessions": account.get::<i64, _>("active_sessions"),
        "active_devices": account.get::<i64, _>("active_devices"),
    });
    response["direct_vaults"] = direct
        .iter()
        .map(|row| {
            json!({
                "vault_id": row.get::<String, _>("vault_id"),
                "owner_username": row.get::<String, _>("owner_username"),
                "role": row.get::<String, _>("role"),
            })
        })
        .collect();
    Ok(Json(response))
}
