use super::{Request, api_cors_layer, apply_response_security_headers, request_id_context};
use axum::Router;
use axum::{body::Body, routing::get};
use tower::ServiceExt;

#[tokio::test]
async fn browser_responses_receive_security_headers_and_path_scoped_cache_policy() {
    let app = Router::new()
        .route("/api/v1/audit", get(|| async { "ok" }))
        .route("/workspace", get(|| async { "ok" }))
        .layer(axum::middleware::from_fn(apply_response_security_headers));

    for (path, expected_cache) in [("/api/v1/audit", "no-store"), ("/workspace", "no-cache")] {
        let response = app
            .clone()
            .oneshot(Request::builder().uri(path).body(Body::empty()).unwrap())
            .await
            .unwrap();
        let headers = response.headers();
        assert!(
            headers["Content-Security-Policy"]
                .to_str()
                .unwrap()
                .contains("frame-ancestors 'none'")
        );
        assert!(
            headers["Content-Security-Policy"]
                .to_str()
                .unwrap()
                .contains("script-src 'self' 'wasm-unsafe-eval'")
        );
        assert_eq!(headers["X-Content-Type-Options"], "nosniff");
        assert_eq!(headers["X-Frame-Options"], "DENY");
        assert_eq!(headers["Referrer-Policy"], "no-referrer");
        assert_eq!(headers["Cache-Control"], expected_cache);
    }
}

#[tokio::test]
async fn capability_and_attachment_cors_preflight_is_exact_origin_only() {
    let expected_origin = "https://web.example.test";
    let Some(cors) = api_cors_layer(Some(expected_origin)) else {
        panic!("valid exact origin must enable API CORS");
    };
    assert!(api_cors_layer(None).is_none());
    let app = Router::new()
        .route("/api/v1/objects", axum::routing::get(|| async { "ok" }))
        .layer(cors)
        .layer(axum::middleware::from_fn(request_id_context));

    let allowed = app
        .clone()
        .oneshot(
            Request::builder()
                .method("OPTIONS")
                .uri("/api/v1/objects")
                .header("origin", expected_origin)
                .header("access-control-request-method", "GET")
                .header(
                    "access-control-request-headers",
                    "authorization,content-type,x-atermius-capability-marker,x-atermius-redaction-marker,range,if-range,x-content-sha256",
                )
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(allowed.status(), axum::http::StatusCode::OK);
    let headers = allowed.headers();
    assert_eq!(headers["access-control-allow-origin"], expected_origin);
    let allowed_headers = headers["access-control-allow-headers"]
        .to_str()
        .unwrap()
        .to_ascii_lowercase();
    for required in [
        "authorization",
        "content-type",
        "x-atermius-capability-marker",
        "x-atermius-redaction-marker",
        "range",
        "if-range",
        "x-content-sha256",
    ] {
        assert!(allowed_headers.contains(required), "missing {required}");
    }

    let actual = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/objects")
                .header("origin", expected_origin)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let exposed = actual.headers()["access-control-expose-headers"]
        .to_str()
        .unwrap()
        .to_ascii_lowercase();
    for required in ["etag", "content-range", "accept-ranges"] {
        assert!(
            exposed.contains(required),
            "missing exposed header {required}"
        );
    }
    assert!(exposed.contains("x-request-id"));
    assert!(actual.headers().contains_key("x-request-id"));

    let rejected = app
        .oneshot(
            Request::builder()
                .method("OPTIONS")
                .uri("/api/v1/objects")
                .header("origin", "https://attacker.example")
                .header("access-control-request-method", "GET")
                .header(
                    "access-control-request-headers",
                    "authorization,x-atermius-capability-marker",
                )
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    // The configured origin may be emitted as a fixed value. A browser
    // at the attacker origin still rejects it because it does not match
    // its own Origin; the server must never echo the untrusted origin.
    assert_ne!(
        rejected
            .headers()
            .get("access-control-allow-origin")
            .and_then(|value| value.to_str().ok()),
        Some("https://attacker.example"),
    );
}
