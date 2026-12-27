use axum::{
    Router,
    routing::{delete, get, post, put},
};
use tower_http::limit::RequestBodyLimitLayer;

use crate::{
    AppState, account_names, cloud_orgs, cloud_ssh, host_activity, instance_roles, share_gateway,
    share_guest, share_links,
};

/// Cloud collaboration routes. Registered only for the SQLite runtime; in the
/// PostgreSQL sync-core runtime they do not exist (and the scope guard keeps
/// returning PG_SYNC_SCOPE_LIMITED), so no partial sharing path is exposed.
pub(crate) fn register(app: Router<AppState>) -> Router<AppState> {
    let guest_body_limit = RequestBodyLimitLayer::new(16 * 1024);
    app.route("/api/v1/vaults/{vault_id}/cloud-ssh", get(cloud_ssh::list).post(cloud_ssh::start))
        .route("/api/v1/vaults/{vault_id}/cloud-ssh/probe", post(cloud_ssh::probe))
        .route("/api/v1/vaults/{vault_id}/cloud-ssh/{session_id}", delete(cloud_ssh::stop))
        .route("/api/v1/vaults/{vault_id}/cloud-ssh/{session_id}/ticket", post(cloud_ssh::ticket))
        .route("/cloud-ssh/v1/connect", get(cloud_ssh::connect))
        .route("/api/v1/vaults/{vault_id}/cloud-ssh/joinable", get(cloud_ssh::joinable))
        .route("/api/v1/vaults/{vault_id}/cloud-ssh/{session_id}/join-requests", post(cloud_ssh::request_join))
        .route("/api/v1/vaults/{vault_id}/cloud-ssh/{session_id}/join-requests/{request_id}", get(cloud_ssh::join_status).delete(cloud_ssh::withdraw_join))
        .route("/api/v1/vaults/{vault_id}/host-activity", get(host_activity::get).put(host_activity::put))
        .route("/api/v1/vaults/{vault_id}/hosts/{host_id}/maintenance", put(host_activity::set_maintenance).delete(host_activity::clear_maintenance))
        .route("/api/v1/share-gateway/keys", get(share_gateway::keys))
        .route(
            "/api/v1/vaults/{vault_id}/share-capsules",
            get(share_gateway::list_capsules),
        )
        .route(
            "/api/v1/vaults/{vault_id}/hosts/{host_id}/gateway-capsule",
            put(share_gateway::put_capsule).delete(share_gateway::delete_capsule),
        )
        .route("/api/v1/share-links", get(share_links::list_my_links))
        .route(
            "/api/v1/share-slugs/{slug}/availability",
            get(share_links::slug_availability),
        )
        .route(
            "/api/v1/vaults/{vault_id}/share-links",
            get(share_links::list_links).post(share_links::create_link),
        )
        .route(
            "/api/v1/vaults/{vault_id}/share-links/{link_id}",
            get(share_links::get_link).put(share_links::update_link),
        )
        .route(
            "/api/v1/vaults/{vault_id}/share-links/{link_id}/revoke",
            post(share_links::revoke_link),
        )
        .route(
            "/api/v1/vaults/{vault_id}/share-links/{link_id}/rotate-secret",
            post(share_links::rotate_secret),
        )
        .route(
            "/api/v1/vaults/{vault_id}/share-links/{link_id}/activity",
            get(share_links::activity),
        )
        .route(
            "/api/v1/vaults/{vault_id}/share-links/{link_id}/guest-sessions/{guest_session_id}/terminate",
            post(share_links::terminate_guest_session),
        )
        .route(
            "/api/v1/vaults/{vault_id}/cloud-audit",
            get(share_links::vault_audit),
        )
        .route(
            "/api/v1/guest/redeem",
            post(share_guest::redeem).route_layer(guest_body_limit.clone()),
        )
        .route("/api/v1/guest/session", get(share_guest::session))
        .route(
            "/api/v1/guest/logout",
            post(share_guest::logout).route_layer(guest_body_limit.clone()),
        )
        .route(
            "/api/v1/guest/connections",
            post(share_guest::create_connection).route_layer(guest_body_limit),
        )
        .route("/gateway/v1/connect", get(share_guest::connect))
        .merge(cloud_orgs::routes())
        .merge(account_names::routes())
        .merge(instance_roles::routes())
}
