use super::{pg_sync_route_is_supported, pg_web_fallback_request_is_supported};
use axum::http::Method;

/// Remote access is single-node in v1: the PostgreSQL runtime keeps every
/// remote-access route fail-closed (design §15) and never serves the
/// WebSocket paths as Web pages.
#[test]
fn pg_sync_scope_keeps_remote_access_routes_fail_closed() {
    for (method, path) in [
        (Method::GET, "/api/v1/remote/devices"),
        (Method::POST, "/api/v1/remote/control-tickets"),
        (Method::POST, "/api/v1/remote/links"),
        (Method::GET, "/api/v1/remote/links"),
        (
            Method::DELETE,
            "/api/v1/remote/links/123e4567-e89b-12d3-a456-426614174000",
        ),
        (Method::POST, "/api/v1/remote/desktop-tickets"),
        (Method::GET, "/remote"),
        (Method::GET, "/remote/v1/control"),
        (Method::GET, "/remote/v1/link"),
        (Method::GET, "/remote/v1/desktop"),
        (Method::HEAD, "/remote/v1/control"),
        (Method::GET, "/remote/v2/control"),
    ] {
        assert!(
            !pg_sync_route_is_supported(&method, path),
            "PG runtime unexpectedly exposes {method} {path}"
        );
        assert!(
            !pg_web_fallback_request_is_supported(&method, path),
            "PG runtime would serve {method} {path} as a Web page"
        );
    }
    // Adjacent names that merely start with the prefix remain pages.
    assert!(pg_web_fallback_request_is_supported(
        &Method::GET,
        "/remote-help"
    ));
}
