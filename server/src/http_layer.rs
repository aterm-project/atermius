//! HTTP request context, browser response policy and static Web fallback.

use crate::{ApiError, AppState, error};
use axum::{
    extract::{OriginalUri, Request},
    http::{HeaderName, HeaderValue, Method, header::CONTENT_TYPE},
    middleware::Next,
    response::{IntoResponse, Response},
};
use tower_http::cors::CorsLayer;
use uuid::Uuid;

#[cfg(test)]
mod request_id_tests;
#[cfg(test)]
mod web_security_tests;

pub(super) fn make_http_request_span(request: &Request) -> tracing::Span {
    let request_id = request
        .extensions()
        .get::<error::RequestContext>()
        .map(error::RequestContext::request_id)
        .unwrap_or("missing");
    let method = match *request.method() {
        Method::GET => "GET",
        Method::HEAD => "HEAD",
        Method::POST => "POST",
        Method::PUT => "PUT",
        Method::PATCH => "PATCH",
        Method::DELETE => "DELETE",
        Method::OPTIONS => "OPTIONS",
        _ => "OTHER",
    };

    // Deliberately omit URI, query, headers, and body from request spans.
    tracing::info_span!(target: crate::HTTP_LOG_TARGET, "http.request", request_id = %request_id, method = method)
}

pub(super) async fn request_id_context(mut request: Request, next: Next) -> Response {
    // Never reflect a caller-provided ID. An untrusted value could contain
    // sensitive text, create log injection, or make unrelated requests look
    // correlated. Generate a canonical UUID and replace the inbound header.
    let request_id = Uuid::new_v4().to_string();
    request.headers_mut().remove("x-request-id");
    let request_context = error::RequestContext::new(
        request_id.clone(),
        request.uri().path().starts_with("/api/"),
    );
    request.extensions_mut().insert(request_context.clone());

    error::with_request_context(request_context, async move {
        let mut response = next.run(request).await;
        response.headers_mut().insert(
            "x-request-id",
            HeaderValue::from_str(&request_id).expect("a canonical UUID is a valid header value"),
        );
        response
    })
    .await
}

pub(super) fn api_cors_layer(public_origin: Option<&str>) -> Option<CorsLayer> {
    let origin = public_origin.and_then(|value| HeaderValue::from_str(value).ok())?;
    Some(
        CorsLayer::new()
            .allow_origin(origin)
            .allow_methods([
                Method::GET,
                Method::POST,
                Method::PUT,
                Method::DELETE,
                Method::OPTIONS,
            ])
            .allow_headers([
                axum::http::header::ACCEPT,
                axum::http::header::ACCEPT_ENCODING,
                axum::http::header::AUTHORIZATION,
                axum::http::header::CONTENT_TYPE,
                axum::http::header::RANGE,
                HeaderName::from_static("if-range"),
                HeaderName::from_static("x-atermius-capability-marker"),
                HeaderName::from_static("x-atermius-redaction-marker"),
                HeaderName::from_static("x-content-sha256"),
            ])
            .expose_headers([
                axum::http::header::ACCEPT_RANGES,
                axum::http::header::CONTENT_RANGE,
                axum::http::header::ETAG,
                axum::http::header::RETRY_AFTER,
                HeaderName::from_static("x-request-id"),
            ]),
    )
}

pub(super) async fn apply_response_security_headers(request: Request, next: Next) -> Response {
    let path = request.uri().path().to_owned();
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    headers.insert(
        "Content-Security-Policy",
        HeaderValue::from_static(
            "default-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'; object-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data:; connect-src 'self' http: https: ws: wss:; worker-src 'self' blob:; manifest-src 'self'",
        ),
    );
    headers.insert(
        "X-Content-Type-Options",
        HeaderValue::from_static("nosniff"),
    );
    headers.insert("X-Frame-Options", HeaderValue::from_static("DENY"));
    headers.insert("Referrer-Policy", HeaderValue::from_static("no-referrer"));
    headers.insert(
        "Permissions-Policy",
        HeaderValue::from_static("camera=(), geolocation=(), microphone=(), payment=()"),
    );
    if path == "/s"
        || path.starts_with("/s/")
        || path == "/join"
        || path.starts_with("/api/v1/guest/")
    {
        // Guest landing/join pages: never cached, isolated browsing context.
        headers.insert(
            "Cross-Origin-Opener-Policy",
            HeaderValue::from_static("same-origin"),
        );
    }
    if path.starts_with("/r/") || path.starts_with("/api/")
        || path.starts_with("/health/")
        || path == "/s"
        || path.starts_with("/s/")
        || path == "/join"
    {
        headers.insert("Cache-Control", HeaderValue::from_static("no-store"));
    } else {
        // Flutter asset names are stable across releases; revalidate them so a
        // browser cannot keep running stale client protocol code indefinitely.
        headers.insert("Cache-Control", HeaderValue::from_static("no-cache"));
    }
    response
}

pub(super) async fn spa_fallback(
    axum::extract::State(state): axum::extract::State<AppState>,
    OriginalUri(uri): OriginalUri,
) -> Response {
    if uri.path() == "/api"
        || uri.path().starts_with("/api/")
        || uri.path() == "/health"
        || uri.path().starts_with("/health/")
        || uri.path() == "/relay"
        || uri.path().starts_with("/relay/")
        || uri.path() == "/gateway"
        || uri.path().starts_with("/gateway/")
    {
        return ApiError::not_found().into_response();
    }
    let Some(web_dir) = state.config.web_dir.as_ref() else {
        return ApiError::not_found().into_response();
    };
    let Ok(root) = tokio::fs::canonicalize(web_dir).await else {
        return ApiError::not_found().into_response();
    };
    let page = uri.path().trim_end_matches('/');
    let marketing = state.online_enabled && (page == "/cloud" || page.starts_with("/cloud/"));
    let portal = page == "/admin" || page == "/user" || page.starts_with("/user/") ||
        matches!(page.strip_prefix("/admin/"), Some("nodes" | "resources" | "users" | "online" | "orders" | "plans" | "finance" | "coupons" | "gifts" | "wallets" | "withdrawals" | "aff" | "links" | "advertisers" | "content" | "tickets" | "settings" | "audit-log" | "groups" | "payments" | "rewards" | "reports"));
    if portal && state.online_enabled && uri.query()!=Some("workspace=1")
        && let Ok(index)=tokio::fs::read(root.join("business/index.html")).await {
        return private_page(index);
    }
    let relative = uri.path().trim_start_matches('/');
    if !relative.is_empty() && !relative.split('/').any(|part| part == "." || part == "..") {
        let candidate = root.join(relative);
        if let Ok(real) = tokio::fs::canonicalize(&candidate).await {
            if real.starts_with(&root) {
                if let Ok(meta) = tokio::fs::metadata(&real).await {
                    let file = if meta.is_dir() {
                        real.join("index.html")
                    } else {
                        real
                    };
                    if let Ok(file) = tokio::fs::canonicalize(&file).await {
                        if file.starts_with(&root) {
                            if let Ok(bytes) = tokio::fs::read(&file).await {
                                // These URLs are also used by the campaign picker. Only
                                // redirect to a validated internal directory with an index.
                                if marketing && file.file_name().is_some_and(|name| name=="index.html")
                                    && !uri.path().ends_with('/') {
                                    let dir = uri.path().strip_suffix("/index.html").unwrap_or(page);
                                    if !dir.bytes().all(|c| c.is_ascii_alphanumeric() || c==b'/' || c==b'-') {
                                        return ApiError::not_found().into_response();
                                    }
                                    let suffix=uri.query().map(|q|format!("?{q}")).unwrap_or_default();
                                    return axum::response::Redirect::permanent(&format!("{dir}/{suffix}")).into_response();
                                }
                                let mime =
                                    match file.extension().and_then(|v| v.to_str()).unwrap_or("") {
                                        "html" => "text/html; charset=utf-8",
                                        "js" => "text/javascript; charset=utf-8",
                                        "mjs" => "text/javascript; charset=utf-8",
                                        "css" => "text/css; charset=utf-8",
                                        "json" => "application/json",
                                        "xml" => "application/xml; charset=utf-8",
                                        "txt" => "text/plain; charset=utf-8",
                                        "svg" => "image/svg+xml",
                                        "png" => "image/png",
                                        "jpg" | "jpeg" => "image/jpeg",
                                        "webp" => "image/webp",
                                        "ico" => "image/x-icon",
                                        "wasm" => "application/wasm",
                                        "woff2" => "font/woff2",
                                        _ => "application/octet-stream",
                                    };
                                let mut response = bytes.into_response();
                                response.headers_mut().insert(
                                    CONTENT_TYPE,
                                    axum::http::HeaderValue::from_static(mime),
                                );
                                if state.online_enabled && mime.starts_with("text/html") && !marketing {
                                    response.headers_mut().insert("x-robots-tag",HeaderValue::from_static("noindex"));
                                }
                                return response;
                            }
                        }
                    }
                }
            }
        }
    }
    if marketing {return ApiError::not_found().into_response();}
    // Missing asset paths should remain 404s; extensionless paths are Flutter SPA routes.
    if uri
        .path()
        .rsplit('/')
        .next()
        .is_some_and(|last| last.contains('.'))
    {
        return ApiError::not_found().into_response();
    }
    let index = match tokio::fs::canonicalize(root.join("index.html")).await {
        Ok(p) if p.starts_with(&root) => p,
        _ => return ApiError::not_found().into_response(),
    };
    match tokio::fs::read(index).await {
        Ok(bytes) if state.online_enabled => private_page(bytes),
        Ok(bytes) => {
            let mut response = bytes.into_response();
            response.headers_mut().insert(
                CONTENT_TYPE,
                axum::http::HeaderValue::from_static("text/html; charset=utf-8"),
            );
            response
        }
        Err(_) => ApiError::not_found().into_response(),
    }
}

fn private_page(bytes:Vec<u8>)->Response{
    let mut response=axum::response::Html(bytes).into_response();
    response.headers_mut().insert("x-robots-tag", HeaderValue::from_static("noindex"));
    response
}
