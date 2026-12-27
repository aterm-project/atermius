//! Compare the sharing HTTP contract with Axum registrations without starting a server.
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

const SPEC: &str = include_str!("../openapi.yaml");
const LIB: &str = include_str!("../src/lib.rs");
const GATEWAY: &str = include_str!("../src/share_gateway.rs");
const LINKS: &str = include_str!("../src/share_links.rs");
const GUEST: &str = include_str!("../src/share_guest.rs");

fn module_or_lib(module: &str) -> String {
    if LIB.contains(&format!("mod {module};")) {
        let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
        std::fs::read_to_string(src.join(format!("{module}.rs"))).unwrap()
    } else {
        LIB.to_owned()
    }
}

// Keep method chains together across rustfmt line breaks. The separate gateway
// WebSocket has no /api/v1 prefix and is outside this HTTP contract.
fn registrations(source: &str) -> BTreeMap<(&str, &str), &str> {
    let mut routes = BTreeMap::new();
    for route in source.split(".route(\"/api/v1/").skip(1) {
        let (path, chain) = route.split_once("\",").unwrap();
        for call in chain.split(".route(").next().unwrap().split(')') {
            let Some((method, handler)) = call.trim_start_matches('.').split_once('(') else {
                continue;
            };
            if handler.starts_with("share_") {
                assert!(routes.insert((path, method), handler).is_none(), "{route}");
            }
        }
    }
    routes
}

// As in the other OpenAPI tests, use the document's indentation. Bound each
// check to one operation, including on paths with two different methods.
fn documented_operations() -> BTreeMap<(&'static str, &'static str), String> {
    let mut operations = BTreeMap::new();
    let paths = SPEC.split_once("\ncomponents:").unwrap().0;
    for section in paths.split("\n  /").skip(1) {
        let (path, body) = section.split_once(":\n").unwrap();
        if !body.contains("tags: [Temporary sharing]") {
            continue;
        }
        let mut lines = body.lines().peekable();
        while let Some(line) = lines.next() {
            let Some(method) = line.strip_prefix("    ").and_then(|s| s.strip_suffix(':')) else {
                continue;
            };
            if !matches!(
                method,
                "get" | "put" | "post" | "delete" | "patch" | "head" | "options" | "trace"
            ) {
                continue;
            }
            let mut operation = String::new();
            while let Some(line) = lines.next_if(|line| line.starts_with("      ")) {
                operation.push_str(line);
                operation.push('\n');
            }
            assert!(
                operation.contains("tags: [Temporary sharing]"),
                "{path} {method}"
            );
            assert!(
                operations.insert((path, method), operation).is_none(),
                "{path} {method}"
            );
        }
    }
    operations
}

#[test]
fn sharing_http_routes_authentication_and_payloads_match_handlers() {
    let source = module_or_lib("cloud_routes")
        .split_whitespace()
        .collect::<String>();
    let routes = registrations(&source);
    let documented = documented_operations();
    assert_eq!(routes.len(), 19);
    assert_eq!(
        routes.keys().map(|(p, _)| p).collect::<BTreeSet<_>>().len(),
        16
    );
    assert_eq!(
        routes.keys().collect::<Vec<_>>(),
        documented.keys().collect::<Vec<_>>()
    );

    for ((path, method), handler) in routes {
        let op = &documented[&(path, method)];
        let (module, name) = handler.split_once("::").unwrap();
        let src = match module {
            "share_gateway" => GATEWAY,
            "share_links" => LINKS,
            "share_guest" => GUEST,
            _ => panic!("unclassified handler {handler}"),
        };
        let body = src
            .split_once(&format!("pub async fn {name}("))
            .unwrap()
            .1
            .split_once("\n}")
            .unwrap()
            .0;
        check_access(handler, path, method, body, op);
        check_payloads(name, body, op);
    }
}

fn check_access(handler: &str, path: &str, method: &str, body: &str, op: &str) {
    let security = match handler {
        "share_gateway::keys" | "share_guest::redeem" => "[]",
        "share_guest::logout" => "[{}, {guestCookie: []}]",
        "share_guest::session" | "share_guest::create_connection" => "[{guestCookie: []}]",
        _ => "[{bearerAuth: []}]",
    };
    assert!(op.contains(&format!("security: {security}")), "{handler}");
    assert_eq!(
        body.contains("current_user("),
        security.contains("bearerAuth"),
        "{handler}"
    );
    assert!(op.contains("PG_SYNC_SCOPE_LIMITED"), "{handler}");
    if handler.starts_with("share_guest::") {
        assert!(body.contains("guest_guard("), "{handler}");
        assert_eq!(
            body.contains("current_guest_tx("),
            security == "[{guestCookie: []}]",
            "{handler}"
        );
        for key in [
            "GuestMarker",
            "GuestFetchSite",
            "GUEST_AUTH_DOMAIN",
            "SHARE_LINK_UNAVAILABLE",
        ] {
            assert!(op.contains(key), "{handler} missing {key}");
        }
        if method == "post" {
            assert!(
                op.contains("GuestOrigin") && op.contains("'413'"),
                "{handler}"
            );
        } else {
            assert!(
                op.contains("GuestOptionalOrigin")
                    && op.contains("name: slug, in: query, required: true")
            );
        }
    } else {
        assert!(
            body.contains("share_links_ready(") || body.contains("require_ready("),
            "{handler}"
        );
        assert!(op.contains("GATEWAY_DISABLED"), "{handler}");
        let write = body.contains("require_owner_write_tx(")
            || body.contains("require_authenticated_vault_write_tx(");
        let owner = write || body.contains("require_owner_read_tx(");
        assert_eq!(owner, path.starts_with("vaults/"), "{handler}");
        assert_eq!(op.contains("VAULT_ROLE_REQUIRED"), owner, "{handler}");
        assert_eq!(op.contains("ClientRedactionMarker"), write, "{handler}");
    }
}

fn check_payloads(name: &str, body: &str, op: &str) {
    let (input, output) = op.split_once("responses:").unwrap();
    let request = body
        .split_once(": Json<")
        .map(|(_, rest)| rest.split_once('>').unwrap().0);
    assert_eq!(input.contains("requestBody:"), request.is_some(), "{name}");
    if let Some(schema) = request {
        assert!(
            input.contains(&format!("#/components/schemas/{schema}'")),
            "{name}"
        );
        assert!(SPEC.contains(&format!("\n    {schema}:\n")), "{schema}");
    }
    assert!(output.contains("'200':"), "{name}");
    assert_eq!(
        output.contains("'201':"),
        body.contains("StatusCode::CREATED"),
        "{name}"
    );
    let response = match name {
        "keys" => "ShareGatewayKeys",
        "list_capsules" => "ShareCapsules",
        "put_capsule" => "ShareCapsule",
        "delete_capsule" => "ShareCapsuleDeleted",
        "list_my_links" | "list_links" => "ShareLinks",
        "slug_availability" => "ShareSlugAvailability",
        "create_link" | "get_link" | "update_link" | "revoke_link" | "rotate_secret" => "ShareLink",
        "activity" => "ShareActivity",
        "terminate_guest_session" => "ShareGuestTerminated",
        "vault_audit" => "CloudAudit",
        "redeem" | "session" => "GuestSession",
        "logout" => "GuestLogout",
        "create_connection" => "GuestTicket",
        _ => panic!("unknown response for {name}"),
    };
    let reference = format!("#/components/schemas/{response}'");
    assert_eq!(
        output.matches(&reference).count(),
        if name == "create_link" { 2 } else { 1 },
        "{name}"
    );
    assert!(SPEC.contains(&format!("\n    {response}:\n")), "{response}");
}

#[test]
fn sharing_runtime_and_guest_boundaries_are_documented() {
    let (before, _) = LIB.split_once("app = cloud_routes").unwrap();
    let (_, runtime_branch) = before.rsplit_once("if state.pg_sync_only {").unwrap();
    assert!(runtime_branch.trim_end().ends_with("} else {"));
    let cloud = include_str!("../src/cloud.rs");
    let readiness = cloud
        .split_once("fn share_links_ready(")
        .unwrap()
        .1
        .split_once("\n}")
        .unwrap()
        .0;
    for prerequisite in [
        "!state.pg_sync_only",
        "links_enabled",
        "config_errors.is_empty()",
        "gateway.is_some()",
        "guacd_address.is_some()",
        "public_origin",
        "!cloud.allow_cidrs.is_empty()",
        "!cloud.allow_ports.is_empty()",
    ] {
        assert!(readiness.contains(prerequisite), "{prerequisite}");
    }
    let capabilities = module_or_lib("instance_capabilities");
    assert!(capabilities.contains("if cloud::share_links_ready("));
    for capability in [
        "share_links",
        "share_gateway_ssh",
        "share_gateway_rdp",
        "share_gateway_vnc",
    ] {
        assert!(capabilities.contains(&format!("\"{capability}\"")));
        assert!(SPEC.contains(capability), "{capability}");
    }
    let sharing = SPEC
        .split_once("  - name: Temporary sharing\n")
        .unwrap()
        .1
        .split_once("\npaths:")
        .unwrap()
        .0;
    for setting in [
        "SQLite only",
        "PG_SYNC_SCOPE_LIMITED",
        "ATERMIUS_SHARE_LINKS_ENABLED=true",
        "ATERMIUS_SHARE_GATEWAY_KEY_FILE",
        "ATERMIUS_PUBLIC_ORIGIN",
        "ATERMIUS_GUACD_ADDRESS",
        "ATERMIUS_SHARE_ALLOW_CIDRS",
        "ATERMIUS_SHARE_ALLOW_PORTS",
        "16 KiB",
    ] {
        assert!(sharing.contains(setting), "{setting}");
    }
    assert!(SPEC.contains("in: cookie\n      name: __Host-atermius-guest"));
    assert!(SPEC.contains("name: X-Atermius-Guest\n      in: header\n      required: true\n      schema: {type: string, const: v1}"));
    let guest = SPEC
        .split_once("\n    GuestSession:\n")
        .unwrap()
        .1
        .lines()
        .take_while(|line| line.starts_with("      "))
        .collect::<String>();
    for private in [
        "host_record_id",
        "target_host",
        "vault_id",
        "redeem_token",
        "guest_session_id",
    ] {
        assert!(!guest.contains(private), "guest schema exposes {private}");
    }
}
