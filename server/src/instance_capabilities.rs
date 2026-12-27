//! Advertise the same Relay transports that the shared ticket and socket
//! handlers accept. PostgreSQL restricts collaboration, not the Relay itself.
use crate::{AppState, account_names, cloud, cloud_ssh, host_activity, relay, remote_contracts};

fn base(pg: bool, relay: bool, guacd: bool) -> Vec<&'static str> {
    let mut c = vec![
        "ciphertext_sync",
        "instance_signing_key",
        "instance_key_transitions",
        "snapshots",
        "revision_history",
        "conflict_history",
        "encrypted_objects",
        "signed_membership",
    ];
    if !pg {
        c.push("device_capability_reports");
    }
    c.push("device_redaction_capability_reports");
    if pg {
        c.push("postgres_sync_core_restricted");
    }
    c.extend([
        "refresh_retry_v1",
        "password_device_enrollment",
        "device_activity",
        "vault_create_device_envelopes",
        "workspace_agent_admin_v1",
    ]);
    if relay {
        c.push("relay");
        if guacd {
            c.push("server_desktop");
        }
    }
    // The DesktopHello parser accepts audio. Older servers refuse the field.
    if guacd && (!pg || relay) {
        c.push("desktop_audio_v1");
    }
    c
}

pub(crate) fn advertised(state: &AppState, credential_visibility: bool) -> Vec<&'static str> {
    let mut c = base(
        state.pg_sync_only,
        relay::relay_available(state),
        state.config.guacd_address.is_some(),
    );
    if state.config.public_origin.is_some() {
        c.push("notifications");
    }
    if !state.pg_sync_only
        && state.config.terminal_collaboration_enabled
        && state.config.public_origin.is_some()
    {
        c.push("terminal_collaboration");
        c.push("terminal_join_v1");
    }
    if credential_visibility {
        c.push("credential_visibility");
    }
    if !state.pg_sync_only
        && remote_contracts::TargetRouter::enabled(state.remote_access.as_ref())
        && state.config.public_origin.is_some()
    {
        c.push("remote_access");
        if state.remote_links.server_desktop_available() {
            c.push("remote_access_server_desktop");
        }
    }
    if cloud_ssh::available(state) {
        c.push("cloud_ssh");
        c.push("cloud_ssh_join_v1");
    }
    if host_activity::available(state) {
        c.push("host_activity_v1");
    }
    if cloud::organizations_ready(state) {
        c.push("organizations");
        c.push("organizations_v2");
        c.push("admin_org_invitations_v1");
        c.push("admin_org_members_v1");
    }
    if !state.pg_sync_only {
        if state.online_enabled {
            c.push("online_center_v1");
            if crate::business::access::enabled(state) {
                c.push("business_entitlements_v1");
            }
            if state.config.web_dir.as_ref().is_some_and(|d| d.join("business/index.html").is_file()) {
                c.push("business_portal_v1");
            }
        }
        c.push("instance_roles_v1");
        c.push("membership_roles_v2");
        c.push(account_names::CAPABILITY);
        c.push(crate::admin::password_reset::CAPABILITY);
    }
    // `order=newest` on the account and instance-admin audit.
    c.push("audit_newest_first");
    if cloud::share_links_ready(state) {
        c.push("share_links");
        c.push("share_gateway_ssh");
        c.push("share_gateway_rdp");
        if state.cloud.config.vnc_enabled {
            c.push("share_gateway_vnc");
        }
    }
    if !state.pg_sync_only
        && state
            .config
            .web_dir
            .as_ref()
            .is_some_and(|d| d.join("index.html").is_file())
    {
        c.push("web_static");
    }
    c
}

#[cfg(test)]
mod tests {
    use super::base;

    #[test]
    fn relay_capabilities_follow_transport_availability_in_both_runtimes() {
        for pg in [false, true] {
            for relay in [false, true] {
                for guacd in [false, true] {
                    let caps = base(pg, relay, guacd);
                    assert_eq!(caps.contains(&"relay"), relay);
                    assert_eq!(caps.contains(&"server_desktop"), relay && guacd);
                    assert_eq!(caps.contains(&"postgres_sync_core_restricted"), pg);
                    assert!(caps.contains(&"vault_create_device_envelopes"));
                    assert!(!caps.contains(&"remote_access"));
                    assert!(!caps.contains(&"cloud_ssh"));
                    if relay && guacd {
                        assert!(caps.contains(&"desktop_audio_v1"));
                    }
                }
            }
        }
    }
}
