//! Instance overview and mobile push queue health.

use super::require_instance_admin_read_tx;
use crate::instance_roles::{
    InstanceCapability as Capability, require_instance_capability_read_tx,
};
use crate::{ApiError, AppState, auth, now_rfc3339};
use axum::{Json, extract::State, http::HeaderMap};
use serde_json::{Value, json};
use sqlx::Row;

pub async fn overview(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    if state.pg_sync_only {
        return crate::pg_admin_overview::overview(&state, &user).await;
    }
    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_capability_read_tx(&mut tx, &state, &user, Capability::OverviewRead).await?;
    let now = now_rfc3339();
    let counts = sqlx::query(
        "SELECT \
         (SELECT COUNT(*) FROM users) AS accounts_total, \
         (SELECT COUNT(*) FROM users WHERE status='active') AS accounts_active, \
         (SELECT COUNT(*) FROM users WHERE status='deleting') AS accounts_deleting, \
         (SELECT COUNT(*) FROM users WHERE status='disabled') AS accounts_disabled, \
         (SELECT COUNT(*) FROM devices d JOIN users u ON u.user_id=d.user_id \
          WHERE d.status='active' AND u.status='active') AS devices_active, \
         (SELECT COUNT(*) FROM vaults WHERE state='active') AS vaults_active, \
         (SELECT COUNT(*) FROM vaults WHERE state='deleting') AS vaults_deleting, \
         (SELECT COALESCE(SUM(size),0) FROM blob_objects) AS stored_bytes, \
         (SELECT COALESCE(SUM(expected_size),0) FROM uploads \
          WHERE state='open' AND expires_at>?) AS reserved_upload_bytes, \
         (SELECT COALESCE(SUM(quota_bytes),0) FROM vaults \
          WHERE state IN ('active','deleting')) AS vault_quota_bytes",
    )
    .bind(&now)
    .fetch_one(&mut *tx)
    .await
    .map_err(ApiError::internal)?;

    let response = json!({
        "instance": {
            "instance_id": state.instance.instance_id.clone(),
            "server_space_id": state.instance.server_space_id.clone(),
            "generation": state.instance.generation.clone(),
            "protocol_version": 1,
        },
        "counts": {
            "accounts_total": counts.get::<i64, _>("accounts_total"),
            "accounts_active": counts.get::<i64, _>("accounts_active"),
            "accounts_deleting": counts.get::<i64, _>("accounts_deleting"),
            "accounts_disabled": counts.get::<i64, _>("accounts_disabled"),
            "devices_active": counts.get::<i64, _>("devices_active"),
            "vaults_active": counts.get::<i64, _>("vaults_active"),
            "vaults_deleting": counts.get::<i64, _>("vaults_deleting"),
            "stored_bytes": counts.get::<i64, _>("stored_bytes"),
            "reserved_upload_bytes": counts.get::<i64, _>("reserved_upload_bytes"),
            "vault_quota_bytes": counts.get::<i64, _>("vault_quota_bytes"),
        },
        "relay": crate::relay::admin_overview_json(&state),
        "database_encryption": state.database_encryption.as_str(),
        "generated_at": now,
    });
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(Json(response))
}

#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct PushHealthCounts {
    pub(crate) registered_endpoints: i64,
    pub(crate) due: i64,
    pub(crate) retry_waiting: i64,
    pub(crate) leased: i64,
    pub(crate) dead_lettered: i64,
}

#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct PushDeliveryCounts {
    pub(crate) accepted: i64,
    pub(crate) invalid_token: i64,
    pub(crate) retryable_failure: i64,
}

#[derive(Debug, Clone)]
pub(crate) struct PushHealthWindow {
    pub(crate) start_date_utc: String,
    pub(crate) end_date_utc: String,
}

pub(crate) fn push_health_response(
    generated_at: String,
    delivery_window: PushHealthWindow,
    apns: PushHealthCounts,
    apns_delivery: PushDeliveryCounts,
    fcm_v1: PushHealthCounts,
    fcm_v1_delivery: PushDeliveryCounts,
) -> Json<Value> {
    let configured = crate::mobile_push::configured_provider();
    let provider = |name: &'static str,
                    kind: crate::mobile_push::PushProviderKind,
                    counts: PushHealthCounts,
                    delivery: PushDeliveryCounts| {
        json!({
            "provider": name,
            "configured": configured.as_ref().is_some_and(|provider| provider.supports(kind)),
            "registered_endpoints": counts.registered_endpoints,
            "due": counts.due,
            "retry_waiting": counts.retry_waiting,
            "leased": counts.leased,
            "dead_lettered": counts.dead_lettered,
            "delivery_results": {
                "accepted": delivery.accepted,
                "invalid_token": delivery.invalid_token,
                "retryable_failure": delivery.retryable_failure,
            },
        })
    };
    Json(json!({
        "generated_at": generated_at,
        "delivery_window": {
            "days": 7,
            "start_date_utc": delivery_window.start_date_utc,
            "end_date_utc": delivery_window.end_date_utc,
        },
        "providers": [
            provider("apns", crate::mobile_push::PushProviderKind::Apns, apns, apns_delivery),
            provider("fcm_v1", crate::mobile_push::PushProviderKind::FcmV1, fcm_v1, fcm_v1_delivery),
        ],
    }))
}

/// Returns a privacy-safe snapshot of the durable mobile push queue and
/// recent daily provider outcomes. The provider readiness flag describes only
/// this process's loaded adapter; queue and outcome counts are shared database
/// state and do not depend on that flag.
pub async fn push_health(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let user = auth::authenticate(&state, &headers).await?;
    if state.pg_sync_only {
        return crate::pg_admin_push_health::push_health(&state, &user).await;
    }

    let mut tx = state.db.begin().await.map_err(ApiError::internal)?;
    require_instance_admin_read_tx(&mut tx, &state, &user).await?;
    let rows = sqlx::query(
        "WITH db_clock AS ( \
             SELECT CAST(strftime('%s','now') AS INTEGER) AS now, \
                    strftime('%Y-%m-%dT%H:%M:%fZ','now') AS generated_at \
         ), provider_keys(provider,sort_order) AS (VALUES ('apns',0),('fcm_v1',1)), \
         endpoint_counts AS ( \
             SELECT provider,COUNT(*) AS registered_endpoints \
             FROM notification_push_endpoints GROUP BY provider \
         ), queue_counts AS ( \
             SELECT e.provider, \
               SUM(CASE WHEN o.requested_seq>o.delivered_seq AND o.dead_lettered=0 \
                              AND o.next_attempt_at<=c.now \
                              AND (o.lease_until IS NULL OR o.lease_until<=c.now) \
                        THEN 1 ELSE 0 END) AS due, \
               SUM(CASE WHEN o.requested_seq>o.delivered_seq AND o.dead_lettered=0 \
                              AND o.lease_until>c.now THEN 1 ELSE 0 END) AS leased, \
               SUM(CASE WHEN o.requested_seq>o.delivered_seq AND o.dead_lettered=0 \
                              AND o.next_attempt_at>c.now THEN 1 ELSE 0 END) AS retry_waiting, \
               SUM(CASE WHEN o.requested_seq>o.delivered_seq AND o.dead_lettered=1 \
                        THEN 1 ELSE 0 END) AS dead_lettered \
             FROM notification_push_outbox o \
             JOIN notification_push_endpoints e ON e.endpoint_id=o.endpoint_id \
             CROSS JOIN db_clock c GROUP BY e.provider \
         ) \
         SELECT c.generated_at, \
                strftime('%Y-%m-%d',((c.now/86400)-6)*86400,'unixepoch') AS window_start_date, \
                strftime('%Y-%m-%d',(c.now/86400)*86400,'unixepoch') AS window_end_date, \
                c.now AS now_epoch,p.provider, \
                COALESCE(ec.registered_endpoints,0) AS registered_endpoints, \
                COALESCE(qc.due,0) AS due, \
                COALESCE(qc.retry_waiting,0) AS retry_waiting, \
                COALESCE(qc.leased,0) AS leased, \
                COALESCE(qc.dead_lettered,0) AS dead_lettered \
         FROM db_clock c CROSS JOIN provider_keys p \
         LEFT JOIN endpoint_counts ec ON ec.provider=p.provider \
         LEFT JOIN queue_counts qc ON qc.provider=p.provider \
         ORDER BY p.sort_order",
    )
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let generated_at = rows
        .first()
        .map(|row| row.get::<String, _>("generated_at"))
        .ok_or_else(|| ApiError::internal("push health provider snapshot is empty"))?;
    let first = rows
        .first()
        .expect("a fixed provider row is always present");
    let window_start_epoch = (first.get::<i64, _>("now_epoch").div_euclid(86_400) - 6) * 86_400;
    let window = PushHealthWindow {
        start_date_utc: first.get("window_start_date"),
        end_date_utc: first.get("window_end_date"),
    };
    let mut apns = PushHealthCounts::default();
    let mut fcm_v1 = PushHealthCounts::default();
    for row in rows {
        let counts = PushHealthCounts {
            registered_endpoints: row.get("registered_endpoints"),
            due: row.get("due"),
            retry_waiting: row.get("retry_waiting"),
            leased: row.get("leased"),
            dead_lettered: row.get("dead_lettered"),
        };
        match row.get::<String, _>("provider").as_str() {
            "apns" => apns = counts,
            "fcm_v1" => fcm_v1 = counts,
            _ => return Err(ApiError::internal("push health provider key is invalid")),
        }
    }
    let delivery_rows = sqlx::query(
        "SELECT provider,outcome,SUM(count) AS total \
         FROM notification_push_delivery_daily \
         WHERE day_start>=? AND day_start<=? GROUP BY provider,outcome",
    )
    .bind(window_start_epoch)
    .bind(window_start_epoch + 6 * 86_400)
    .fetch_all(&mut *tx)
    .await
    .map_err(ApiError::internal)?;
    let mut apns_delivery = PushDeliveryCounts::default();
    let mut fcm_v1_delivery = PushDeliveryCounts::default();
    for row in delivery_rows {
        let provider = row.get::<String, _>("provider");
        let outcome = row.get::<String, _>("outcome");
        let counts = match provider.as_str() {
            "apns" => &mut apns_delivery,
            "fcm_v1" => &mut fcm_v1_delivery,
            _ => return Err(ApiError::internal("push health provider key is invalid")),
        };
        let total = row.get("total");
        match outcome.as_str() {
            "accepted" => counts.accepted = total,
            "invalid_token" => counts.invalid_token = total,
            "retryable_failure" => counts.retryable_failure = total,
            _ => return Err(ApiError::internal("push health outcome key is invalid")),
        }
    }
    tx.commit().await.map_err(ApiError::internal)?;
    Ok(push_health_response(
        generated_at,
        window,
        apns,
        apns_delivery,
        fcm_v1,
        fcm_v1_delivery,
    ))
}

#[cfg(test)]
mod push_health_tests {
    use super::{PushDeliveryCounts, PushHealthCounts, PushHealthWindow, push_health_response};

    #[test]
    fn push_health_dto_is_fixed_and_configured_means_loaded_adapter_support() {
        let response = push_health_response(
            "2026-10-11T12:00:00.000Z".to_owned(),
            PushHealthWindow {
                start_date_utc: "2026-10-05".to_owned(),
                end_date_utc: "2026-10-11".to_owned(),
            },
            PushHealthCounts {
                registered_endpoints: 5,
                due: 2,
                retry_waiting: 1,
                leased: 1,
                dead_lettered: 1,
            },
            PushDeliveryCounts {
                accepted: 8,
                invalid_token: 1,
                retryable_failure: 2,
            },
            PushHealthCounts::default(),
            PushDeliveryCounts::default(),
        )
        .0;
        assert_eq!(response.as_object().unwrap().len(), 3);
        assert!(response.get("generated_at").is_some());
        assert_eq!(response["delivery_window"]["days"], 7);
        assert_eq!(response["delivery_window"]["start_date_utc"], "2026-10-05");
        assert_eq!(response["delivery_window"]["end_date_utc"], "2026-10-11");
        assert!(response.get("providers").is_some());
        assert_eq!(response["generated_at"], "2026-10-11T12:00:00.000Z");
        let providers = response["providers"].as_array().unwrap();
        assert_eq!(providers.len(), 2);
        assert_eq!(providers[0]["provider"], "apns");
        assert_eq!(providers[1]["provider"], "fcm_v1");
        assert_eq!(providers[0]["registered_endpoints"], 5);
        assert_eq!(providers[0]["due"], 2);
        assert_eq!(providers[0]["retry_waiting"], 1);
        assert_eq!(providers[0]["leased"], 1);
        assert_eq!(providers[0]["dead_lettered"], 1);
        assert_eq!(providers[0]["delivery_results"]["accepted"], 8);
        assert_eq!(providers[0]["delivery_results"]["invalid_token"], 1);
        assert_eq!(providers[0]["delivery_results"]["retryable_failure"], 2);
        for (row, kind) in providers.iter().zip([
            crate::mobile_push::PushProviderKind::Apns,
            crate::mobile_push::PushProviderKind::FcmV1,
        ]) {
            let expected_configured = crate::mobile_push::configured_provider()
                .as_ref()
                .is_some_and(|provider| provider.supports(kind));
            assert_eq!(row["configured"], expected_configured);
            assert_eq!(row.as_object().unwrap().len(), 8);
        }
    }
}
