use super::{Request, make_http_request_span, request_id_context};
use crate::ApiError;
use axum::Router;
use axum::{body::Body, routing::post};
use std::{
    io,
    sync::{Arc, Mutex},
    time::Duration,
};
use tower::ServiceExt;
use tower_http::trace::TraceLayer;
use tracing_subscriber::fmt::format::FmtSpan;

#[derive(Clone)]
struct SharedLog(Arc<Mutex<Vec<u8>>>);

impl io::Write for SharedLog {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for SharedLog {
    type Writer = Self;

    fn make_writer(&'a self) -> Self::Writer {
        self.clone()
    }
}

#[tokio::test(flavor = "current_thread")]
async fn generated_request_id_matches_api_error_header_and_trace_without_logging_secrets() {
    let captured_logs = Arc::new(Mutex::new(Vec::new()));
    let subscriber = tracing_subscriber::fmt()
        .without_time()
        .with_ansi(false)
        .with_max_level(tracing::Level::TRACE)
        .with_span_events(FmtSpan::NEW)
        .with_writer(SharedLog(captured_logs.clone()))
        .finish();
    let _subscriber_guard = tracing::subscriber::set_default(subscriber);

    let app = Router::new()
        .route(
            "/api/v1/test-error",
            post(|| async { Err::<&'static str, _>(ApiError::internal("INTERNAL_SENTINEL")) }),
        )
        .layer(
            TraceLayer::new_for_http()
                .make_span_with(make_http_request_span)
                .on_failure(|_failure, latency: Duration, span: &tracing::Span| {
                    tracing::error!(
                        parent: span,
                        latency_ms = latency.as_millis() as u64,
                        error_category = "transport_or_server",
                        "HTTP request failed"
                    );
                }),
        )
        .layer(axum::middleware::from_fn(request_id_context));

    let response = app
        .oneshot(
            Request::builder()
                .method("POST")
                .uri("/api/v1/test-error?query_marker=QUERY_SECRET")
                .header("x-request-id", "caller-controlled-id/secret")
                .header("authorization", "Bearer AUTH_SECRET")
                .header("content-type", "text/plain")
                .body(Body::from("BODY_SECRET"))
                .unwrap(),
        )
        .await
        .unwrap();

    assert_eq!(
        response.status(),
        axum::http::StatusCode::INTERNAL_SERVER_ERROR
    );
    let header_id = response
        .headers()
        .get("x-request-id")
        .unwrap()
        .to_str()
        .unwrap()
        .to_owned();
    let parsed_id = uuid::Uuid::parse_str(&header_id).unwrap();
    assert_eq!(parsed_id.to_string(), header_id, "ID must be canonical");
    let body = axum::body::to_bytes(response.into_body(), 16 * 1024)
        .await
        .unwrap();
    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(body["error"]["request_id"], header_id);
    assert_eq!(body["error"]["code"], "INTERNAL");
    assert_eq!(body["error"]["message"], "request could not be completed");
    assert!(!body.to_string().contains("INTERNAL_SENTINEL"));

    let logs = String::from_utf8(captured_logs.lock().unwrap().clone()).unwrap();
    assert!(
        logs.contains(&header_id),
        "request trace must carry response ID"
    );
    assert!(
        logs.lines()
            .any(|line| line.contains("http.request") && line.contains(&header_id)),
        "the tracing span itself must carry the response ID"
    );
    assert!(
        logs.contains("INTERNAL"),
        "safe API error category is logged"
    );
    for secret in [
        "caller-controlled-id",
        "QUERY_SECRET",
        "AUTH_SECRET",
        "BODY_SECRET",
        "INTERNAL_SENTINEL",
    ] {
        assert!(!logs.contains(secret), "logs leaked {secret}");
    }
}
