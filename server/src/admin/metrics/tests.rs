use crate::admin::test_support::{seed_admin_session, test_config, test_state};
use axum::{
    Router,
    body::Body,
    http::{Method, Request, StatusCode, header},
};
use http_body_util::BodyExt;
use serde_json::Value;
use sqlx::Row;
use std::{fs, sync::Arc};
use tower::ServiceExt;
use uuid::Uuid;

async fn call_api(
    app: Router,
    method: Method,
    path: &str,
    bearer: Option<&str>,
) -> (StatusCode, Vec<u8>) {
    let mut request = Request::builder().method(method).uri(path);
    if let Some(bearer) = bearer {
        request = request.header(header::AUTHORIZATION, format!("Bearer {bearer}"));
    }
    let response = app
        .oneshot(request.body(Body::empty()).unwrap())
        .await
        .unwrap();
    let status = response.status();
    let body = response
        .into_body()
        .collect()
        .await
        .unwrap()
        .to_bytes()
        .to_vec();
    (status, body)
}

async fn call_api_with_body(
    app: Router,
    method: Method,
    path: &str,
    bearer: Option<&str>,
    body: &'static [u8],
) -> (StatusCode, Vec<u8>) {
    let mut request = Request::builder().method(method).uri(path);
    if let Some(bearer) = bearer {
        request = request.header(header::AUTHORIZATION, format!("Bearer {bearer}"));
    }
    let response = app
        .oneshot(request.body(Body::from(body)).unwrap())
        .await
        .unwrap();
    let status = response.status();
    let body = response
        .into_body()
        .collect()
        .await
        .unwrap()
        .to_bytes()
        .to_vec();
    (status, body)
}

fn response_json(body: &[u8]) -> Value {
    serde_json::from_slice(body).expect("API response should contain JSON")
}

#[tokio::test]
async fn metrics_emits_object_delete_queue_counts_with_fixed_state_labels() {
    let (mut state, _data_dir) = test_state().await;
    Arc::make_mut(&mut state.config).admin_usernames =
        vec!["metrics-admin@example.test".to_owned()];
    let (_, _, admin_access) = seed_admin_session(&state, "metrics-admin@example.test").await;
    let app = crate::router(state.clone()).await;
    let (empty_status, empty_body) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&admin_access),
    )
    .await;
    assert_eq!(empty_status, StatusCode::OK);
    let empty_exposition = String::from_utf8(empty_body).unwrap();
    assert!(empty_exposition.contains("atermius_object_delete_queue{state=\"pending\"} 0\n"));
    assert!(empty_exposition.contains("atermius_object_delete_queue{state=\"retry_wait\"} 0\n"));
    assert!(empty_exposition.contains("atermius_object_delete_queue{state=\"quarantined\"} 0\n"));

    let fixtures = [
        ("pending", None, 0_i64, "pending-marker-one"),
        ("pending", None, 0_i64, "pending-marker-two"),
        (
            "retry_wait",
            Some("remote_unavailable"),
            1_i64,
            "retry-marker",
        ),
        (
            "quarantined",
            Some("integrity_mismatch"),
            2_i64,
            "quarantined-marker",
        ),
    ];
    let mut private_values = Vec::new();
    for (queue_state, failure_category, attempt_count, marker) in fixtures {
        let queue_id = Uuid::new_v4().to_string();
        let store_id = Uuid::new_v4().to_string();
        sqlx::query(
            "INSERT INTO object_delete_queue(\
             queue_id,storage_backend,storage_key,storage_store_id,expected_size,\
             expected_sha256,state,attempt_count,next_attempt_at,last_failure_category,created_at\
             ) VALUES(?,'filesystem',?,?,1,? ,?,?,4102444800,?,'2099-01-01T00:00:00Z')",
        )
        .bind(&queue_id)
        .bind(marker)
        .bind(&store_id)
        .bind("a".repeat(64))
        .bind(queue_state)
        .bind(attempt_count)
        .bind(failure_category)
        .execute(&state.db)
        .await
        .unwrap();
        private_values.extend([queue_id, store_id, marker.to_owned()]);
    }

    for (provider, result) in [
        (
            crate::mobile_push::PushProviderKind::Apns,
            crate::mobile_push::PushSendResult::Accepted,
        ),
        (
            crate::mobile_push::PushProviderKind::Apns,
            crate::mobile_push::PushSendResult::InvalidToken,
        ),
        (
            crate::mobile_push::PushProviderKind::Apns,
            crate::mobile_push::PushSendResult::RetryableFailure,
        ),
        (
            crate::mobile_push::PushProviderKind::FcmV1,
            crate::mobile_push::PushSendResult::Accepted,
        ),
        (
            crate::mobile_push::PushProviderKind::FcmV1,
            crate::mobile_push::PushSendResult::InvalidToken,
        ),
        (
            crate::mobile_push::PushProviderKind::FcmV1,
            crate::mobile_push::PushSendResult::RetryableFailure,
        ),
    ] {
        crate::mobile_push::record_push_send_result(provider, result);
    }

    let (status, body) = call_api(
        app,
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let exposition = String::from_utf8(body).unwrap();
    assert!(exposition.contains("atermius_object_delete_queue{state=\"pending\"} 2\n"));
    assert!(exposition.contains("atermius_object_delete_queue{state=\"retry_wait\"} 1\n"));
    assert!(exposition.contains("atermius_object_delete_queue{state=\"quarantined\"} 1\n"));
    assert!(exposition.contains("# TYPE atermius_object_delete_queue gauge\n"));
    assert!(exposition.contains("# TYPE atermius_mobile_push_send_results_total counter\n"));
    assert!(exposition.contains("not device receipt or sync"));
    for provider in ["apns", "fcm_v1"] {
        for outcome in ["accepted", "invalid_token", "retryable_failure"] {
            let prefix = format!(
                "atermius_mobile_push_send_results_total{{provider=\"{provider}\",outcome=\"{outcome}\"}} "
            );
            let sample = exposition
                .lines()
                .find(|line| line.starts_with(&prefix))
                .expect("fixed push result sample should be present");
            assert!(sample.strip_prefix(&prefix).unwrap().parse::<u64>().is_ok());
        }
    }
    for private_value in private_values {
        assert!(!exposition.contains(&private_value));
    }
    assert!(!exposition.contains("provider-error-secret-marker"));
}

#[tokio::test]
async fn metrics_emit_remote_access_series_only_while_remote_access_is_enabled() {
    // Remote access needs the public origin when the state is opened.
    let data_dir =
        std::env::temp_dir().join(format!("atermius-admin-remote-metrics-{}", Uuid::new_v4()));
    crate::secure_file::create_private_data_dir(&data_dir).unwrap();
    let database_url = format!("sqlite://{}/atermius.db?mode=rwc", data_dir.display());
    let mut config = test_config(data_dir.clone());
    config.public_origin = Some("https://app.example.test".into());
    config.admin_usernames = vec!["remote-metrics-admin@example.test".to_owned()];
    let state = crate::open_state(&database_url, config).await.unwrap();
    let (_, _, admin_access) =
        seed_admin_session(&state, "remote-metrics-admin@example.test").await;
    let app = crate::router(state.clone()).await;
    let (status, body) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let exposition = String::from_utf8(body).unwrap();
    assert!(
        !exposition.contains("atermius_remote_access_"),
        "{exposition}"
    );

    state.remote_access.set_config(crate::RemoteAccessConfig {
        enabled: true,
        ..crate::RemoteAccessConfig::default()
    });
    let (status, body) = call_api(
        app,
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let exposition = String::from_utf8(body).unwrap();
    for series in [
        "atermius_remote_access_control_connections 0\n",
        "atermius_remote_access_online_devices 0\n",
        "atermius_remote_access_accepting_devices 0\n",
        "atermius_remote_access_active_links 0\n",
        "atermius_remote_access_pending_links 0\n",
        "atermius_remote_access_server_desktop_bridges 0\n",
        "atermius_remote_access_link_bytes_total 0\n",
    ] {
        assert!(
            exposition.contains(series),
            "{series} missing from {exposition}"
        );
    }
    assert!(exposition.contains("# TYPE atermius_remote_access_link_bytes_total counter\n"));
    state.db.close().await;
    let _ = std::fs::remove_dir_all(&data_dir);
}

#[tokio::test]
async fn metrics_emits_only_the_last_recorded_local_backup_success_timestamp() {
    let (mut state, _data_dir) = test_state().await;
    Arc::make_mut(&mut state.config).admin_usernames =
        vec!["metrics-admin@example.test".to_owned()];
    let (_, _, admin_access) = seed_admin_session(&state, "metrics-admin@example.test").await;
    let app = crate::router(state.clone()).await;

    let (empty_status, empty_body) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&admin_access),
    )
    .await;
    assert_eq!(empty_status, StatusCode::OK);
    let empty_exposition = String::from_utf8(empty_body).unwrap();
    assert!(empty_exposition.contains("atermius_backup_last_success_timestamp_seconds 0\n"));

    crate::backup_status::record_backup_success(
        &state.config.data_dir,
        987_654_321,
        987_654_321_987_654_321,
    )
    .unwrap();
    let expected_timestamp =
        crate::backup_status::last_success_timestamp_seconds(&state.config.data_dir)
            .unwrap()
            .unwrap();
    crate::backup_status::record_backup_failure(&state.config.data_dir).unwrap();

    let (status, body) = call_api(
        app,
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let exposition = String::from_utf8(body).unwrap();
    assert!(exposition.contains("# TYPE atermius_backup_last_success_timestamp_seconds gauge\n"));
    assert!(exposition.contains(&format!(
        "atermius_backup_last_success_timestamp_seconds {expected_timestamp}\n"
    )));
    assert!(!exposition.contains("987654321"));
    assert!(!exposition.contains("987654321987654321"));
    assert!(!exposition.contains("backup-status.json"));
}

#[tokio::test]
async fn metrics_credential_is_scoped_rotatable_revocable_and_persistent() {
    let (mut state, data_dir) = test_state().await;
    Arc::make_mut(&mut state.config).admin_usernames =
        vec!["metrics-admin@example.test".to_owned()];
    let (_, _, admin_access) = seed_admin_session(&state, "metrics-admin@example.test").await;
    let (_, _, ordinary_access) = seed_admin_session(&state, "metrics-member@example.test").await;
    let app = crate::router(state.clone()).await;

    let (status, body) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let status_json = response_json(&body);
    assert_eq!(status_json["active"], false);
    assert!(status_json["updated_at"].is_null());

    let (status, _) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics-credential",
        Some(&ordinary_access),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    let (status, _) = call_api(
        app.clone(),
        Method::POST,
        "/api/v1/admin/metrics-credential",
        Some(&ordinary_access),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    let (status, body) = call_api(
        app.clone(),
        Method::POST,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let issued = response_json(&body);
    assert_eq!(issued.as_object().unwrap().len(), 2);
    let first_credential = issued["credential"].as_str().unwrap().to_owned();
    assert!(first_credential.starts_with("atm_"));
    assert_eq!(first_credential.len(), 47);
    assert!(issued["created_at"].as_str().is_some());

    let stored_verifier: Vec<u8> = sqlx::query_scalar(
        "SELECT verifier FROM instance_metrics_credential WHERE credential_id=1",
    )
    .fetch_one(&state.db)
    .await
    .unwrap();
    assert_eq!(stored_verifier.len(), 32);
    assert_ne!(stored_verifier, first_credential.as_bytes());
    assert_eq!(
        stored_verifier,
        super::metrics_credential_verifier(&state, &first_credential)
            .unwrap()
            .to_vec()
    );

    let (status, body) = call_api_with_body(
        app.clone(),
        Method::POST,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
        b"{}",
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(response_json(&body)["error"]["code"], "INVALID_REQUEST");
    let (status, _) = call_api_with_body(
        app.clone(),
        Method::DELETE,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
        b"unexpected",
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&first_credential),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::OK,
        "rejected bodies must not change state"
    );

    let (status, body) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let status_text = String::from_utf8(body).unwrap();
    assert!(!status_text.contains(&first_credential));
    assert!(!status_text.contains(&hex::encode(&stored_verifier)));

    let (status, _) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&first_credential),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let (status, body) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/me",
        Some(&first_credential),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body:?}");
    let (status, _) = call_api(
        app.clone(),
        Method::GET,
        "/api/v1/admin/metrics-credential",
        Some(&first_credential),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let database_url = format!("sqlite://{}/atermius.db?mode=rwc", data_dir.display());
    state.db.close().await;
    let mut restarted = crate::open_state(&database_url, test_config(data_dir.clone()))
        .await
        .unwrap();
    Arc::make_mut(&mut restarted.config).admin_usernames =
        vec!["metrics-admin@example.test".to_owned()];
    let restarted_app = crate::router(restarted.clone()).await;
    let (status, _) = call_api(
        restarted_app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&first_credential),
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    let (status, body) = call_api(
        restarted_app.clone(),
        Method::POST,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let second_credential = response_json(&body)["credential"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_ne!(first_credential, second_credential);
    let second_verifier: Vec<u8> = sqlx::query_scalar(
        "SELECT verifier FROM instance_metrics_credential WHERE credential_id=1",
    )
    .fetch_one(&restarted.db)
    .await
    .unwrap();
    let (status, _) = call_api(
        restarted_app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&first_credential),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    let (status, _) = call_api(
        restarted_app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&second_credential),
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    let (status, body) = call_api(
        restarted_app.clone(),
        Method::DELETE,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(response_json(&body)["revoked"], true);
    let (status, _) = call_api(
        restarted_app.clone(),
        Method::GET,
        "/api/v1/admin/metrics",
        Some(&second_credential),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    let audit_rows = sqlx::query(
        "SELECT event_id,scope_type,scope_id,actor_user_id,actor_device_id,action, \
         resource_type,resource_id,result,occurred_at,source FROM audit_events \
         WHERE action IN ('admin.metrics_credential_rotated','admin.metrics_credential_revoked')",
    )
    .fetch_all(&restarted.db)
    .await
    .unwrap();
    assert_eq!(audit_rows.len(), 3);
    for row in &audit_rows {
        assert!(row.get::<Option<String>, _>("resource_id").is_none());
        let audit_fields = [
            row.get::<i64, _>("event_id").to_string(),
            row.get::<String, _>("scope_type"),
            row.get::<String, _>("scope_id"),
            row.get::<Option<String>, _>("actor_user_id")
                .unwrap_or_default(),
            row.get::<Option<String>, _>("actor_device_id")
                .unwrap_or_default(),
            row.get::<String, _>("action"),
            row.get::<String, _>("resource_type"),
            row.get::<String, _>("result"),
            row.get::<i64, _>("occurred_at").to_string(),
            row.get::<String, _>("source"),
        ]
        .join("|");
        assert!(!audit_fields.contains(&first_credential));
        assert!(!audit_fields.contains(&second_credential));
        assert!(!audit_fields.contains(&hex::encode(&stored_verifier)));
        assert!(!audit_fields.contains(&hex::encode(&second_verifier)));
    }
    let (status, body) = call_api(
        restarted_app,
        Method::GET,
        "/api/v1/admin/metrics-credential",
        Some(&admin_access),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(response_json(&body)["active"], false);

    restarted.db.close().await;
    fs::remove_dir_all(data_dir).unwrap();
}
