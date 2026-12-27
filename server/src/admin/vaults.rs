//! Vault metadata and quota management.

use super::{MAX_ADMIN_PAGE_OFFSET, parse_page_number};
use crate::instance_roles::{
    InstanceCapability as Capability, precheck_instance_capability,
    require_instance_capability_read_tx, require_instance_capability_write_tx,
};
use crate::{ApiError, AppState, audit, auth, now_rfc3339};
use axum::{
    Json,
    extract::{Path, Query, State, rejection::JsonRejection},
    http::HeaderMap,
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::Row;
use uuid::Uuid;

const DEFAULT_VAULT_PAGE_SIZE: u32 = 50;
const MAX_VAULT_PAGE_SIZE: u32 = 100;
const MAX_ADMIN_VAULT_QUOTA_BYTES: i64 = 1_i64 << 40;

#[derive(Debug, Deserialize)]
pub struct VaultListQuery {
    limit: Option<String>,
    offset: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UpdateVaultQuotaRequest {
    quota_bytes: i64,
}

pub async fn list_vaults(
    State(state): State<AppState>,
    headers: HeaderMap,
    Query(query): Query<VaultListQuery>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let limit = parse_page_number(
        query.limit.as_deref(),
        DEFAULT_VAULT_PAGE_SIZE,
        1,
        MAX_VAULT_PAGE_SIZE,
        "INVALID_LIMIT",
    )?;
    let offset = parse_page_number(
        query.offset.as_deref(),
        0,
        0,
        MAX_ADMIN_PAGE_OFFSET,
        "INVALID_OFFSET",
    )?;

    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_vaults::list_vaults(
                &state,
                &user,
                &state.config.admin_usernames,
                i64::from(limit),
                i64::from(offset),
            )
            .await?,
        ));
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, Capability::VaultsRead).await?;
    let now = now_rfc3339();
    let total: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM vaults WHERE state IN ('active','deleting')")
            .fetch_one(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    let rows = sqlx::query(
        "SELECT v.vault_id,v.owner_user_id,u.username AS owner_username,v.state,\
         COALESCE((SELECT SUM(b.size) FROM blob_objects b WHERE b.vault_id=v.vault_id),0) AS stored_bytes,\
         COALESCE((SELECT SUM(up.expected_size) FROM uploads up WHERE up.vault_id=v.vault_id \
                   AND up.state='open' AND up.expires_at>?),0) AS reserved_upload_bytes,\
         v.quota_bytes,v.created_at \
         FROM vaults v JOIN users u ON u.user_id=v.owner_user_id \
         WHERE v.state IN ('active','deleting') \
         ORDER BY v.created_at DESC,v.vault_id ASC LIMIT ? OFFSET ?",
    )
    .bind(&now)
    .bind(i64::from(limit))
    .bind(i64::from(offset))
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let vaults: Vec<Value> = rows
        .into_iter()
        .map(|row| {
            json!({
                "vault_id": row.get::<String, _>("vault_id"),
                "owner_user_id": row.get::<String, _>("owner_user_id"),
                "owner_username": row.get::<String, _>("owner_username"),
                "state": row.get::<String, _>("state"),
                "stored_bytes": row.get::<i64, _>("stored_bytes"),
                "reserved_upload_bytes": row.get::<i64, _>("reserved_upload_bytes"),
                "quota_bytes": row.get::<i64, _>("quota_bytes"),
                "created_at": row.get::<String, _>("created_at"),
            })
        })
        .collect();
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "vaults": vaults,
        "total": total,
        "limit": limit,
        "offset": offset,
    })))
}

pub async fn update_vault_quota(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(vault_id): Path<String>,
    request: Result<Json<UpdateVaultQuotaRequest>, JsonRejection>,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    let Json(request) = request.map_err(|_| {
        ApiError::bad_request(
            "INVALID_QUOTA",
            "request body must contain a valid quota_bytes integer",
        )
    })?;
    validate_vault_id(&vault_id)?;
    if !(1..=MAX_ADMIN_VAULT_QUOTA_BYTES).contains(&request.quota_bytes) {
        return Err(ApiError::bad_request(
            "INVALID_QUOTA",
            "quota_bytes must be between 1 byte and 1 TiB",
        ));
    }

    if state.pg_sync_only {
        return Ok(Json(
            crate::pg_admin_vaults::update_vault_quota(
                &state,
                &user,
                &state.config.admin_usernames,
                &vault_id,
                request.quota_bytes,
            )
            .await?,
        ));
    }

    // Reject ordinary authenticated users before acquiring SQLite's global
    // writer. The allowlist is checked again together with the live session.
    precheck_instance_capability(&state, &user.user_id, Capability::VaultsQuota).await?;
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_write_tx(&mut tx, &state, &user, Capability::VaultsQuota).await?;

    // Acquire the SQLite writer before reading usage so quota decisions and
    // object reservations cannot race each other.
    let locked = sqlx::query("UPDATE vaults SET state=state WHERE vault_id=?")
        .bind(&vault_id)
        .execute(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
    if locked.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    let now = now_rfc3339();
    let row = sqlx::query(
        "SELECT v.state,v.quota_bytes,\
         COALESCE((SELECT SUM(b.size) FROM blob_objects b WHERE b.vault_id=v.vault_id),0) AS stored_bytes,\
         COALESCE((SELECT SUM(up.expected_size) FROM uploads up WHERE up.vault_id=v.vault_id \
                   AND up.state='open' AND up.expires_at>?),0) AS reserved_upload_bytes \
         FROM vaults v WHERE v.vault_id=?",
    )
    .bind(&now)
    .bind(&vault_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let vault_state: String = row.get("state");
    if vault_state != "active" {
        return Err(ApiError::conflict(
            "VAULT_NOT_ACTIVE",
            "quota can only be changed for an active vault",
        ));
    }
    let stored_bytes: i64 = row.get("stored_bytes");
    let reserved_upload_bytes: i64 = row.get("reserved_upload_bytes");
    let used_bytes = stored_bytes.saturating_add(reserved_upload_bytes);
    if request.quota_bytes < used_bytes {
        return Err(ApiError::conflict(
            "QUOTA_BELOW_USAGE",
            "quota_bytes cannot be lower than completed and reserved storage",
        )
        .with_details(json!({
            "stored_bytes": stored_bytes,
            "reserved_upload_bytes": reserved_upload_bytes,
            "used_bytes": used_bytes,
            "requested_quota_bytes": request.quota_bytes,
        })));
    }
    let previous_quota: i64 = row.get("quota_bytes");
    if previous_quota != request.quota_bytes {
        sqlx::query("UPDATE vaults SET quota_bytes=? WHERE vault_id=? AND state='active'")
            .bind(request.quota_bytes)
            .bind(&vault_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
    }
    audit::record_instance_admin_event_tx(
        &mut tx,
        &state,
        &user.user_id,
        &user.device_id,
        "admin.vault_quota_set",
        "vault",
        Some(&vault_id),
        chrono::Utc::now().timestamp(),
    )
    .await?;
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(json!({
        "vault_id": vault_id,
        "quota_bytes": request.quota_bytes,
        "stored_bytes": stored_bytes,
        "reserved_upload_bytes": reserved_upload_bytes,
        "updated_at": now,
    })))
}

fn validate_vault_id(vault_id: &str) -> Result<(), ApiError> {
    let parsed = Uuid::parse_str(vault_id)
        .map_err(|_| ApiError::bad_request("INVALID_VAULT_ID", "vault id is invalid"))?;
    if parsed.to_string() != vault_id {
        return Err(ApiError::bad_request(
            "INVALID_VAULT_ID",
            "vault id must use canonical lowercase UUID format",
        ));
    }
    Ok(())
}
