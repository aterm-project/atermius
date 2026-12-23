//! Vault managers: editors the owner appoints to look after membership and
//! keys. SQLite only. `manager` is a flag of a signed member entry, never a
//! role; `vault_members.manager` follows the signed manifest.
//!
//! Who may sign which step mirrors the client
//! (`apps/client/lib/crypto/membership_rules.dart`); see
//! protocol/API-CONTRACT.md "Membership signing rules".
use std::collections::{BTreeMap, BTreeSet};

use axum::{
    Json,
    extract::{Path, State},
    http::{HeaderMap, StatusCode},
};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use sqlx::{Row, Sqlite, Transaction};

use crate::{ApiError, AppState, auth, auth::AuthUser, control};

pub(crate) const MAX_MANAGERS: usize = 10;
/// A device unused this long no longer holds up appointing managers.
const DORMANT_DAYS: i64 = 30;
const REPORT_FORMAT: &str = "atermius-membership-roles-v2";

/// A `vault_members m` joined with `users u` whose manager appointment is in
/// force: an organization that lowered or withdrew the grant ends it at once.
macro_rules! effective_manager {
    () => {
        "m.manager=1 AND m.role='editor' AND m.state='active' AND u.status='active' \
         AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions r WHERE r.vault_id=m.vault_id AND r.user_id=m.user_id)"
    };
}

/// The one place that decides manager authority. `device_id` is the device
/// acting now, or `None` when only the account is in question.
pub(crate) async fn is_manager<'e>(
    db: impl sqlx::Executor<'e, Database = Sqlite>,
    vault_id: &str,
    user_id: &str,
    device_id: Option<&str>,
) -> Result<bool, ApiError> {
    sqlx::query_scalar(concat!(
        "SELECT EXISTS(SELECT 1 FROM vault_members m JOIN users u ON u.user_id=m.user_id \
         JOIN vaults v ON v.vault_id=m.vault_id AND v.state='active' \
         WHERE m.vault_id=?1 AND m.user_id=?2 AND (?3 IS NULL OR EXISTS(SELECT 1 FROM devices d \
         WHERE d.device_id=?3 AND d.user_id=?2 AND d.status='active')) AND ",
        effective_manager!(),
        ")"
    ))
    .bind(vault_id)
    .bind(user_id)
    .bind(device_id)
    .fetch_one(db)
    .await
    .map_err(ApiError::internal)
}

/// For what an owner or a manager may do. `role` is the caller's role as the
/// Vault access check returned it. True when they act as a manager.
pub(crate) async fn require_owner_or_manager<'e>(
    db: impl sqlx::Executor<'e, Database = Sqlite>,
    role: &str,
    vault_id: &str,
    user: &AuthUser,
) -> Result<bool, ApiError> {
    if role == "owner" {
        return Ok(false);
    }
    if is_manager(db, vault_id, &user.user_id, Some(&user.device_id)).await? {
        return Ok(true);
    }
    Err(ApiError::forbidden(
        "VAULT_ROLE_REQUIRED",
        "owner or Vault manager role is required",
    ))
}

/// Usernames of the managers who can act now.
pub(crate) async fn manager_names_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
) -> Result<Vec<String>, ApiError> {
    sqlx::query_scalar(concat!(
        "SELECT u.username FROM vault_members m JOIN users u ON u.user_id=m.user_id WHERE m.vault_id=? AND ",
        effective_manager!(),
        " ORDER BY u.username"
    ))
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)
}

// ---------------------------------------------------------------------------
// Signed manifest rules (pure)
// ---------------------------------------------------------------------------

type Members<'a> = BTreeMap<&'a str, &'a Map<String, Value>>;

fn text<'a>(member: &'a Map<String, Value>, key: &str) -> &'a str {
    member.get(key).and_then(Value::as_str).unwrap_or_default()
}

/// Every entry of a manifest, checked as the client checks it.
fn parse_members(manifest: &Value) -> Result<Members<'_>, &'static str> {
    let list = manifest
        .get("members")
        .and_then(Value::as_array)
        .filter(|list| !list.is_empty())
        .ok_or("membership manifest has no members")?;
    let mut members = Members::new();
    for value in list {
        let member = value.as_object().ok_or("membership member is invalid")?;
        let id = text(member, "user_id");
        let role = text(member, "role");
        let state = text(member, "state");
        if !crate::is_canonical_uuid(id)
            || !["owner", "editor", "viewer"].contains(&role)
            || !["active", "invited", "revoked"].contains(&state)
            || member.get("manager").is_some_and(|flag| {
                flag != &Value::Bool(true) || role != "editor" || state != "active"
            })
            || members.insert(id, member).is_some()
        {
            return Err("membership manifest contains an invalid member");
        }
    }
    Ok(members)
}

fn sole_owner<'a>(members: &Members<'a>) -> Result<&'a str, &'static str> {
    let mut owners = members
        .iter()
        .filter(|(_, m)| text(m, "role") == "owner" && text(m, "state") == "active");
    match (owners.next(), owners.next()) {
        (Some((id, _)), None) => Ok(id),
        _ => Err("membership manifest must keep exactly one active owner"),
    }
}

fn flagged(member: Option<&&Map<String, Value>>) -> bool {
    member.is_some_and(|m| m.get("manager") == Some(&Value::Bool(true)))
}

/// Accounts a manifest marks as managers.
pub(crate) fn managers_in(manifest: Option<&Value>) -> BTreeSet<String> {
    manifest
        .and_then(|m| m.get("members"))
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|m| m.get("manager") == Some(&Value::Bool(true)))
        .filter_map(|m| m.get("user_id").and_then(Value::as_str))
        .map(str::to_owned)
        .collect()
}

/// Equality of the signed bytes, as the client compares.
fn same(left: &Map<String, Value>, right: &Map<String, Value>, ignored: &[&str]) -> bool {
    let strip = |m: &Map<String, Value>| {
        let mut m = m.clone();
        for key in ignored {
            m.remove(*key);
        }
        crate::jcs(&Value::Object(m)).ok()
    };
    matches!((strip(left), strip(right)), (Some(a), Some(b)) if a == b)
}

const STEP_FIELDS: [&str; 4] = [
    "key_epoch",
    "display_name_envelope",
    "members",
    "signer_device_id",
];

/// Only known fields, and the signed Vault name is not dropped.
fn body_allowed(previous: &Value, next: &Value, extra: &[&str]) -> bool {
    next.as_object().is_some_and(|body| {
        body.keys()
            .all(|key| STEP_FIELDS.contains(&key.as_str()) || extra.contains(&key.as_str()))
    }) && (previous.get("display_name_envelope").is_none()
        || next
            .get("display_name_envelope")
            .is_some_and(|v| !v.is_null()))
}

fn epochs(previous: &Value, next: &Value) -> Option<(i64, i64)> {
    Some((
        previous.get("key_epoch")?.as_i64()?,
        next.get("key_epoch")?.as_i64()?,
    ))
}

/// Rule 2: a step signed by a manager (`_checkManagerStep`).
pub(crate) fn validate_manager_step(previous: &Value, next: &Value) -> Result<(), &'static str> {
    const REFUSED: &str = "a Vault manager may not make this membership change";
    let before = parse_members(previous)?;
    let after = parse_members(next)?;
    let owner = sole_owner(&before)?;
    sole_owner(&after)?;
    let Some((previous_epoch, epoch)) = epochs(previous, next) else {
        return Err(REFUSED);
    };
    if !body_allowed(previous, next, &[])
        || (epoch != previous_epoch && Some(epoch) != previous_epoch.checked_add(1))
        || !before.keys().all(|id| after.contains_key(id))
    {
        return Err(REFUSED);
    }
    for (id, member) in &after {
        let old = before.get(id);
        if old.is_some_and(|old| same(old, member, &[])) {
            continue;
        }
        if *id == owner
            || flagged(old)
            || flagged(Some(member))
            || text(member, "role") == "owner"
            || old.is_some_and(|old| text(old, "role") == "owner")
            || !member.keys().all(|key| {
                ["user_id", "role", "state", "encryption_key_fingerprint"].contains(&key.as_str())
            })
        {
            return Err(REFUSED);
        }
        // Changing someone who has access needs a new key.
        if old.is_some_and(|old| text(old, "state") != "revoked") && epoch == previous_epoch {
            return Err(REFUSED);
        }
    }
    Ok(())
}

/// Rule 3: a manager takes over from `owner` (`_checkSuccession`). The server
/// only accepts a former owner who is revoked.
pub(crate) fn validate_succession_step(
    previous: &Value,
    next: &Value,
    signer: &str,
    owner: &str,
) -> Result<(), &'static str> {
    const REFUSED: &str = "succession may only replace the owner with the signing Vault manager";
    let before = parse_members(previous)?;
    let after = parse_members(next)?;
    let succession = next
        .get("succession")
        .and_then(Value::as_object)
        .ok_or(REFUSED)?;
    let from = text(succession, "from_user_id");
    let to = text(succession, "to_user_id");
    if succession.len() != 2
        || !body_allowed(previous, next, &["succession"])
        || from == to
        || from != owner
        || from != sole_owner(&before)?
        || to != signer
        || !flagged(before.get(to))
        || !before.keys().eq(after.keys())
        || !epochs(previous, next).is_some_and(|(p, n)| p.checked_add(1) == Some(n))
    {
        return Err(REFUSED);
    }
    let former = after[from];
    let successor = after[to];
    if text(former, "role") != "editor"
        || text(former, "state") != "revoked"
        || flagged(Some(&former))
        || !same(before[from], former, &["role", "state"])
        || text(successor, "role") != "owner"
        || text(successor, "state") != "active"
        || flagged(Some(&successor))
        || !same(before[to], successor, &["role", "manager"])
        || before
            .iter()
            .any(|(id, m)| *id != from && *id != to && !same(m, after[id], &[]))
    {
        return Err(REFUSED);
    }
    Ok(())
}

/// Appointing or removing managers changes nothing but `manager` flags.
/// Returns the accounts newly appointed.
fn validate_appointment_step(previous: &Value, next: &Value) -> Result<Vec<String>, &'static str> {
    const REFUSED: &str = "appointing managers may change only the manager flag";
    let before = parse_members(previous)?;
    let after = parse_members(next)?;
    let body = |manifest: &Value| {
        let mut body = manifest.as_object().cloned().unwrap_or_default();
        for key in [
            "members",
            "signer_device_id",
            "ownership_transfer",
            "succession",
        ] {
            body.remove(key);
        }
        body
    };
    if !same(&body(previous), &body(next), &[])
        || !before.keys().eq(after.keys())
        || before
            .iter()
            .any(|(id, m)| !same(m, after[id], &["manager"]))
    {
        return Err(REFUSED);
    }
    let old = managers_in(Some(previous));
    let new = managers_in(Some(next));
    if old == new {
        return Err("no manager was appointed or removed");
    }
    Ok(new.difference(&old).cloned().collect())
}

// ---------------------------------------------------------------------------
// Stored chain and column
// ---------------------------------------------------------------------------

/// The signed manifest body of one stored version.
pub(crate) async fn stored_manifest_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    version: i64,
) -> Result<Option<Value>, ApiError> {
    let stored: Option<String> = sqlx::query_scalar(
        "SELECT manifest_json FROM membership_manifests WHERE vault_id=? AND membership_version=?",
    )
    .bind(vault_id)
    .bind(version)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let Some(stored) = stored else {
        return Ok(None);
    };
    let record: Value = serde_json::from_str(&stored).map_err(ApiError::internal)?;
    Ok(record.get("manifest").cloned())
}

/// Accounts the previous manifest lists that no longer exist. Purging an
/// account removes its member row, while its signed entry stays: entries are
/// revoked, never dropped. Without this, one purged account would stop every
/// later invitation and rotation of the Vault.
pub(crate) async fn purged_accounts_tx(
    tx: &mut Transaction<'_, Sqlite>,
    previous: Option<&Value>,
) -> Result<BTreeSet<String>, ApiError> {
    let ids: Vec<&str> = previous
        .and_then(|m| m.get("members"))
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|m| m.get("user_id").and_then(Value::as_str))
        .collect();
    let gone: Vec<String> = sqlx::query_scalar(
        "SELECT j.value FROM json_each(?) j WHERE NOT EXISTS(SELECT 1 FROM users u WHERE u.user_id=j.value)",
    )
    .bind(json!(ids).to_string())
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    Ok(gone.into_iter().collect())
}

/// Makes `vault_members.manager` match an accepted manifest and records who
/// gained or lost the appointment. Runs in the transaction that stores it.
pub(crate) async fn apply_managers_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    manifest: &Value,
    user: &AuthUser,
) -> Result<(), ApiError> {
    let next = managers_in(Some(manifest));
    let current: BTreeSet<String> =
        sqlx::query_scalar("SELECT user_id FROM vault_members WHERE vault_id=? AND manager=1")
            .bind(vault_id)
            .fetch_all(&mut **tx)
            .await
            .map_err(ApiError::internal)?
            .into_iter()
            .collect();
    let removed = current
        .difference(&next)
        .map(|id| (id, 0_i64, "vault.manager_removed"));
    let added = next
        .difference(&current)
        .map(|id| (id, 1_i64, "vault.manager_appointed"));
    for (member_id, flag, action) in removed.chain(added) {
        let changed =
            sqlx::query("UPDATE vault_members SET manager=? WHERE vault_id=? AND user_id=?")
                .bind(flag)
                .bind(vault_id)
                .bind(member_id)
                .execute(&mut **tx)
                .await
                .map_err(ApiError::internal)?;
        if changed.rows_affected() == 0 {
            // A purged account: its signed entry has no row any more.
            continue;
        }
        crate::audit::record_vault_event_tx(
            tx,
            vault_id,
            Some(&user.user_id),
            Some(&user.device_id),
            action,
            "membership",
            Some(member_id),
            crate::audit::AuditSource::Api,
            chrono::Utc::now().timestamp(),
        )
        .await?;
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// Device reports
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MembershipRolesReport {
    format: String,
    account_id: String,
    device_id: String,
    signature: String,
}

pub async fn put_device_report(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(report): Json<MembershipRolesReport>,
) -> Result<Json<Value>, ApiError> {
    let user = crate::current_user(&state, &headers).await?;
    if report.format != REPORT_FORMAT
        || report.account_id != user.user_id
        || report.device_id != user.device_id
    {
        return Err(ApiError::bad_request(
            "INVALID_MEMBERSHIP_ROLES_REPORT",
            "report must identify the current account and device",
        ));
    }
    let signed = json!({"format": report.format, "account_id": report.account_id, "device_id": report.device_id});
    let bytes = crate::jcs(&signed)?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_tx(&mut tx, &user).await?;
    let public: String = sqlx::query_scalar(
        "SELECT signing_public_key FROM devices WHERE device_id=? AND user_id=? AND status='active'",
    )
    .bind(&user.device_id)
    .bind(&user.user_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(ApiError::internal)?
    .ok_or_else(|| ApiError::forbidden("DEVICE_REVOKED", "device is not active"))?;
    auth::verify_key_signature(&public, &report.signature, &bytes)?;
    sqlx::query(
        "INSERT INTO device_membership_roles(device_id,user_id,report_json,signature,reported_at) VALUES(?,?,?,?,?) \
         ON CONFLICT(device_id) DO UPDATE SET user_id=excluded.user_id,report_json=excluded.report_json,signature=excluded.signature,reported_at=excluded.reported_at",
    )
    .bind(&user.device_id)
    .bind(&user.user_id)
    .bind(signed.to_string())
    .bind(&report.signature)
    .bind(crate::now_rfc3339())
    .execute(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({"accepted": true})))
}

// ---------------------------------------------------------------------------
// Managers of a Vault
// ---------------------------------------------------------------------------

/// Active devices of active members that have not reported the capability:
/// those in the way, and those unused for [`DORMANT_DAYS`]. A dormant one that
/// returns with an old client refuses a manager-signed list, and keeps what it
/// has, until it is updated. Device ids are given for `caller`'s own only.
///
/// A device was last used when it last signed in or refreshed its session,
/// which is one refresh lifetime before that session's expiry.
async fn unready_devices_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    caller: &str,
) -> Result<(Vec<Value>, Vec<Value>), ApiError> {
    let rows = sqlx::query(
        "SELECT user_id,username,device_id,name,strftime('%Y-%m-%dT%H:%M:%SZ',used) AS last_used,used<=julianday('now')-?1 AS dormant FROM \
         (SELECT u.user_id,u.username,d.device_id,d.name,COALESCE((SELECT MAX(julianday(s.refresh_expires_at))-?2 FROM sessions s \
          WHERE s.user_id=d.user_id AND s.device_id=d.device_id),julianday(d.created_at)) AS used \
         FROM vault_members m JOIN users u ON u.user_id=m.user_id AND u.status='active' \
         JOIN devices d ON d.user_id=u.user_id AND d.status='active' \
         LEFT JOIN device_membership_roles p ON p.device_id=d.device_id AND p.user_id=d.user_id \
         WHERE m.vault_id=?3 AND m.state='active' AND p.device_id IS NULL \
         AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions r WHERE r.vault_id=m.vault_id AND r.user_id=m.user_id AND r.max_role='none')) \
         ORDER BY username,name,device_id",
    )
    .bind(DORMANT_DAYS)
    .bind(auth::REFRESH_TTL_DAYS)
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let (mut blocking, mut dormant) = (Vec::new(), Vec::new());
    for row in rows {
        let user_id: String = row.get("user_id");
        let mut device = json!({
            "username": row.get::<String, _>("username"),
            "device_name": row.get::<String, _>("name"),
            "last_used_at": row.get::<Option<String>, _>("last_used"),
        });
        if user_id == caller {
            device["device_id"] = json!(row.get::<String, _>("device_id"));
        }
        device["user_id"] = json!(user_id);
        // An unreadable date blocks.
        if row.get::<Option<bool>, _>("dormant") == Some(true) {
            dormant.push(device);
        } else {
            blocking.push(device);
        }
    }
    Ok((blocking, dormant))
}

async fn overview_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    user: &AuthUser,
) -> Result<Value, ApiError> {
    let managers = sqlx::query(
        "SELECT u.user_id,u.username FROM vault_members m JOIN users u ON u.user_id=m.user_id \
         WHERE m.vault_id=? AND m.manager=1 AND m.role='editor' AND m.state='active' ORDER BY u.username",
    )
    .bind(vault_id)
    .fetch_all(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let owner = sqlx::query(
        "SELECT u.user_id,u.username,u.status FROM vaults v JOIN users u ON u.user_id=v.owner_user_id WHERE v.vault_id=?",
    )
    .bind(vault_id)
    .fetch_one(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let owner_id: String = owner.get("user_id");
    let owner_status: String = owner.get("status");
    let manager = is_manager(&mut **tx, vault_id, &user.user_id, Some(&user.device_id)).await?;
    let (unready, dormant) = if manager || owner_id == user.user_id {
        unready_devices_tx(tx, vault_id, &user.user_id).await?
    } else {
        Default::default()
    };
    // Whoever takes over sends these members no key.
    let unavailable: Vec<String> = if manager {
        sqlx::query_scalar(
            "SELECT m.user_id FROM vault_members m JOIN users u ON u.user_id=m.user_id \
             WHERE m.vault_id=? AND m.state<>'revoked' AND u.status<>'active' ORDER BY m.user_id",
        )
        .bind(vault_id)
        .fetch_all(&mut **tx)
        .await
        .map_err(ApiError::internal)?
    } else {
        Vec::new()
    };
    Ok(json!({
        "managers": managers.iter().map(|row| json!({
            "user_id": row.get::<String, _>("user_id"),
            "username": row.get::<String, _>("username"),
        })).collect::<Vec<_>>(),
        "unready_devices": unready,
        "dormant_devices": dormant,
        "owner": {"user_id": owner_id, "username": owner.get::<String, _>("username"), "status": owner_status},
        "can_succeed": manager && owner_status == "disabled",
        "unavailable_user_ids": unavailable,
    }))
}

pub async fn get_managers(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
) -> Result<Json<Value>, ApiError> {
    let user = crate::current_user(&state, &headers).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    crate::require_active_session_device_read_tx(&mut tx, &user).await?;
    crate::require_vault_read_snapshot_tx(&mut tx, &user.user_id, &vault_id).await?;
    let body = overview_tx(&mut tx, &vault_id, &user).await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(body))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PutManagersRequest {
    membership: control::ManifestInput,
}

fn owner_required() -> ApiError {
    ApiError::forbidden("VAULT_ROLE_REQUIRED", "owner role is required")
}

pub async fn put_managers(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
    Json(req): Json<PutManagersRequest>,
) -> Result<Json<Value>, ApiError> {
    let user = crate::current_user(&state, &headers).await?;
    let (role, _, _) = crate::require_vault(&state, &user.user_id, &vault_id, true).await?;
    if role != "owner" {
        return Err(owner_required());
    }
    let (digest, full) = control::signed_manifest(
        &state,
        &user,
        &vault_id,
        &req.membership,
        control::Step::Appointment,
    )
    .await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    let (role, _, version) =
        crate::require_authenticated_vault_write_tx(&mut tx, &user, &vault_id).await?;
    if role != "owner" {
        return Err(owner_required());
    }
    if Some(req.membership.membership_version) != version.checked_add(1) {
        return Err(ApiError::conflict(
            "MEMBERSHIP_VERSION_CONFLICT",
            "membership version must advance by one",
        ));
    }
    let previous = stored_manifest_tx(&mut tx, &vault_id, version)
        .await?
        .ok_or_else(|| ApiError::invalid_envelope("Vault has no signed membership to build on"))?;
    let next = &req.membership.manifest;
    let appointed =
        validate_appointment_step(&previous, next).map_err(ApiError::invalid_envelope)?;
    for member_id in &appointed {
        let eligible: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM vault_members m JOIN users u ON u.user_id=m.user_id \
             WHERE m.vault_id=? AND m.user_id=? AND m.role='editor' AND m.state='active' AND u.status='active' \
             AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions r WHERE r.vault_id=m.vault_id AND r.user_id=m.user_id))",
        )
        .bind(&vault_id)
        .bind(member_id)
        .fetch_one(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if !eligible {
            return Err(ApiError::conflict(
                "MANAGER_NOT_ELIGIBLE",
                "a manager must be an active, unrestricted editor",
            ));
        }
    }
    if !appointed.is_empty() {
        let purged = purged_accounts_tx(&mut tx, Some(&previous)).await?;
        if managers_in(Some(next)).difference(&purged).count() > MAX_MANAGERS {
            return Err(ApiError::conflict(
                "MANAGER_LIMIT",
                "a Vault can have at most 10 managers",
            ));
        }
        if !unready_devices_tx(&mut tx, &vault_id, &user.user_id)
            .await?
            .0
            .is_empty()
        {
            return Err(ApiError::new(
                StatusCode::CONFLICT,
                "MANAGER_DEVICES_NOT_READY",
                "every member device must support Vault managers first",
            ));
        }
    }
    control::persist_manifest(&mut tx, &vault_id, &user, &req.membership, &digest, &full).await?;
    apply_managers_tx(&mut tx, &vault_id, next, &user).await?;
    let mut body = overview_tx(&mut tx, &vault_id, &user).await?;
    body["membership_version"] = json!(req.membership.membership_version);
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(body))
}
