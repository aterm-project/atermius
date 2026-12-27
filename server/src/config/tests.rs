use super::{
    DEFAULT_ACTIVE_RECOVERY_CHALLENGE_CAP, MAX_ACTIVE_RECOVERY_CHALLENGE_CAP,
    MAX_BACKUP_RETENTION_COUNT, VaultLimits, bounded_value, parse_admin_usernames,
    parse_backup_retention_count, retired_relay_env_vars_in_use,
};
use crate::acquire_maintenance_run_lock;
use std::ffi::OsStr;

#[test]
fn vault_limits_default_and_bound_operator_overrides() {
    assert_eq!(
        VaultLimits::from_values(None, None),
        VaultLimits {
            max_vaults_per_user: 50,
            max_members_per_vault: 100,
        }
    );
    assert_eq!(
        VaultLimits::from_values(Some("4096".into()), Some("1000".into())),
        VaultLimits {
            max_vaults_per_user: 4096,
            max_members_per_vault: 1000,
        }
    );
    assert_eq!(
        VaultLimits::from_values(Some("1".into()), Some("1".into())),
        VaultLimits {
            max_vaults_per_user: 1,
            max_members_per_vault: 1,
        }
    );
    for invalid in ["0", "4097", "-1", "many"] {
        assert_eq!(
            VaultLimits::from_values(Some(invalid.into()), Some(invalid.into())),
            VaultLimits {
                max_vaults_per_user: 50,
                max_members_per_vault: 100,
            },
            "invalid bounded limit {invalid:?} must fall back to its default"
        );
    }
}

#[test]
fn active_recovery_challenge_cap_defaults_and_bounds_operator_override() {
    const DEFAULT: i64 = DEFAULT_ACTIVE_RECOVERY_CHALLENGE_CAP;
    const MAXIMUM: i64 = MAX_ACTIVE_RECOVERY_CHALLENGE_CAP;
    assert_eq!(bounded_value(None, DEFAULT, 1, MAXIMUM), DEFAULT);
    assert_eq!(bounded_value(Some("1".into()), DEFAULT, 1, MAXIMUM), 1);
    assert_eq!(
        bounded_value(Some(MAXIMUM.to_string()), DEFAULT, 1, MAXIMUM),
        MAXIMUM
    );
    for invalid in ["0", "100001", "-1", "not-a-number"] {
        assert_eq!(
            bounded_value(Some(invalid.into()), DEFAULT, 1, MAXIMUM),
            DEFAULT,
            "invalid Recovery capacity {invalid:?} must fall back to its default"
        );
    }
}

#[test]
fn backup_retention_count_is_optional_and_strictly_bounded() {
    assert_eq!(parse_backup_retention_count(None), Ok(None));
    assert_eq!(
        parse_backup_retention_count(Some(OsStr::new("1"))),
        Ok(Some(1))
    );
    assert_eq!(
        parse_backup_retention_count(Some(OsStr::new("1000"))),
        Ok(Some(MAX_BACKUP_RETENTION_COUNT))
    );
    for invalid in ["", "0", "-1", "+1", "1001", "1.0", " 2", "2 ", "many"] {
        assert!(
            parse_backup_retention_count(Some(OsStr::new(invalid))).is_err(),
            "invalid retention count {invalid:?} must fail closed"
        );
    }
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt;
        assert!(parse_backup_retention_count(Some(OsStr::from_bytes(b"\xff"))).is_err());
    }
}

#[test]
fn instance_admin_allowlist_normalizes_deduplicates_and_fails_closed() {
    assert_eq!(parse_admin_usernames(None), Vec::<String>::new());
    assert_eq!(parse_admin_usernames(Some("  ")), Vec::<String>::new());
    assert_eq!(
        parse_admin_usernames(Some(" Admin@Example.TEST,admin@example.test ")),
        ["admin@example.test"]
    );
    assert_eq!(
        parse_admin_usernames(Some("admin@example.test,not a name")),
        Vec::<String>::new()
    );
    assert_eq!(
        parse_admin_usernames(Some("Owner,admin@example.test")),
        ["owner", "admin@example.test"]
    );
}

#[test]
fn retired_relay_allowlist_variables_are_only_reported_when_set() {
    let env = |pairs: &'static [(&'static str, &'static str)]| {
        move |name: &str| {
            pairs
                .iter()
                .find(|(key, _)| *key == name)
                .map(|(_, value)| std::ffi::OsString::from(value))
        }
    };
    assert!(retired_relay_env_vars_in_use(env(&[])).is_empty());
    assert!(
        retired_relay_env_vars_in_use(env(&[
            ("ATERMIUS_RELAY_ALLOW_CIDRS", ""),
            ("ATERMIUS_RELAY_ALLOW_PORTS", "  "),
            ("ATERMIUS_RELAY_ENABLED", "true"),
        ]))
        .is_empty()
    );
    assert_eq!(
        retired_relay_env_vars_in_use(env(&[("ATERMIUS_RELAY_ALLOW_CIDRS", "10.0.0.0/8")])),
        ["ATERMIUS_RELAY_ALLOW_CIDRS"]
    );
    assert_eq!(
        retired_relay_env_vars_in_use(env(&[
            ("ATERMIUS_RELAY_ALLOW_PORTS", "22,0,not-a-port"),
            ("ATERMIUS_RELAY_ALLOW_CIDRS", "not-a-cidr"),
        ])),
        ["ATERMIUS_RELAY_ALLOW_CIDRS", "ATERMIUS_RELAY_ALLOW_PORTS"]
    );
}

#[test]
fn object_gc_grace_configuration_is_bounded() {
    const DEFAULT: i64 = 7 * 24 * 60 * 60;
    const MAXIMUM: i64 = 90 * 24 * 60 * 60;
    assert_eq!(bounded_value(None, DEFAULT, 60, MAXIMUM), DEFAULT);
    assert_eq!(bounded_value(Some("60".into()), DEFAULT, 60, MAXIMUM), 60);
    assert_eq!(
        bounded_value(Some(MAXIMUM.to_string()), DEFAULT, 60, MAXIMUM),
        MAXIMUM
    );
    for invalid in ["59", "7776001", "-1", "not-a-number"] {
        assert_eq!(
            bounded_value(Some(invalid.into()), DEFAULT, 60, MAXIMUM),
            DEFAULT
        );
    }
}

#[test]
fn account_deletion_grace_configuration_is_bounded() {
    const DEFAULT: i64 = 7 * 24 * 60 * 60;
    const MAXIMUM: i64 = 90 * 24 * 60 * 60;
    assert_eq!(bounded_value(None, DEFAULT, 60, MAXIMUM), DEFAULT);
    assert_eq!(bounded_value(Some("60".into()), DEFAULT, 60, MAXIMUM), 60);
    assert_eq!(
        bounded_value(Some(MAXIMUM.to_string()), DEFAULT, 60, MAXIMUM),
        MAXIMUM
    );
    for invalid in ["59", "7776001", "-1", "not-a-number"] {
        assert_eq!(
            bounded_value(Some(invalid.into()), DEFAULT, 60, MAXIMUM),
            DEFAULT
        );
    }
}

#[cfg(unix)]
#[test]
fn runtime_lock_is_owner_only_and_rejects_symlinks() {
    use std::{
        fs,
        os::unix::fs::{PermissionsExt, symlink},
    };

    let data_dir =
        std::env::temp_dir().join(format!("atermius-runtime-lock-{}", uuid::Uuid::new_v4()));
    fs::create_dir(&data_dir).unwrap();
    fs::set_permissions(&data_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let lock = crate::acquire_runtime_lock(&data_dir).unwrap();
    assert_eq!(
        fs::metadata(data_dir.join("server.lock"))
            .unwrap()
            .permissions()
            .mode()
            & 0o777,
        0o600
    );
    drop(lock);

    fs::remove_file(data_dir.join("server.lock")).unwrap();
    let outside = data_dir.with_extension("lock-target");
    fs::write(&outside, b"not a lock").unwrap();
    symlink(&outside, data_dir.join("server.lock")).unwrap();
    assert!(crate::acquire_runtime_lock(&data_dir).is_err());

    fs::remove_dir_all(data_dir).unwrap();
    fs::remove_file(outside).unwrap();
}

#[cfg(unix)]
#[test]
fn maintenance_run_lock_is_private_and_excludes_another_app_state() {
    use std::{fs, os::unix::fs::PermissionsExt};

    let data_dir = std::env::temp_dir().join(format!(
        "atermius-maintenance-file-lock-{}",
        uuid::Uuid::new_v4()
    ));
    fs::create_dir(&data_dir).unwrap();
    fs::set_permissions(&data_dir, fs::Permissions::from_mode(0o700)).unwrap();
    let lock = acquire_maintenance_run_lock(&data_dir).unwrap();
    assert_eq!(
        fs::metadata(data_dir.join("maintenance.lock"))
            .unwrap()
            .permissions()
            .mode()
            & 0o777,
        0o600
    );
    let conflict = acquire_maintenance_run_lock(&data_dir).unwrap_err();
    assert_eq!(conflict.body.code, "MAINTENANCE_ALREADY_RUNNING");
    drop(lock);
    acquire_maintenance_run_lock(&data_dir).unwrap();
    fs::remove_dir_all(data_dir).unwrap();
}
