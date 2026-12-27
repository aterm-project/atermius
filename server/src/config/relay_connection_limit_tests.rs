use super::*;

#[test]
fn relay_connections_per_user_defaults_to_64_and_stays_within_the_global_cap() {
    assert_eq!(relay_max_connections_per_user(None), 64);
    assert_eq!(relay_max_connections_per_user(Some("8".into())), 8);
    assert_eq!(relay_max_connections_per_user(Some("256".into())), 256);
    for invalid in ["0", "257", "-1", "many", ""] {
        assert_eq!(
            relay_max_connections_per_user(Some(invalid.into())),
            DEFAULT_RELAY_MAX_CONNECTIONS_PER_USER,
            "{invalid}"
        );
    }
}
