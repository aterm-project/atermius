//! PostgreSQL tool invocation, service configuration, target identity and readiness checks.

use std::{path::Path, process::Stdio, str::FromStr};

use sha2::{Digest, Sha256};
use sqlx::{
    PgPool, Row,
    postgres::{PgConnectOptions, PgPoolOptions},
};

use crate::{ApiError, AppState};

use super::catalog::restore_stage_archive_dir;
use super::files::write_private_file;
use super::pg_stage::PG_RESTORE_CONTROL_SCHEMA;
use super::{PG_BACKUP_SCHEMA_VERSION, configured_backup_paths};

pub(super) async fn connect_postgres_target(database_url: &str) -> Result<PgPool, ApiError> {
    let options = PgConnectOptions::from_str(database_url).map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target is unavailable",
        )
    })?;
    tokio::time::timeout(
        std::time::Duration::from_secs(12),
        PgPoolOptions::new()
            .max_connections(1)
            .connect_with(options),
    )
    .await
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target is unavailable",
        )
    })?
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target is unavailable",
        )
    })
}

pub(super) fn pg_restore_target_fingerprint(database_url: &str) -> String {
    hex::encode(Sha256::digest(database_url.as_bytes()))
}

pub(super) async fn postgres_restore_target_identity(
    database_url: &str,
) -> Result<(i64, String), ApiError> {
    let pool = connect_postgres_target(database_url).await?;
    let identity = sqlx::query(
        "SELECT current_database() AS database_name, \
                (SELECT oid::BIGINT FROM pg_database WHERE datname=current_database()) AS database_oid",
    )
    .fetch_one(&pool)
    .await
    .map_err(|_| {
        ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target identity is unavailable",
        )
    })?;
    let database_name: String = identity
        .try_get("database_name")
        .map_err(ApiError::internal)?;
    let database_oid: i64 = identity
        .try_get("database_oid")
        .map_err(ApiError::internal)?;
    pool.close().await;
    if database_oid <= 0 || database_name.is_empty() || database_name.len() > 63 {
        return Err(ApiError::conflict(
            "RESTORE_TARGET_UNAVAILABLE",
            "the isolated PostgreSQL restore target identity is invalid",
        ));
    }
    Ok((database_oid, database_name))
}

pub(super) async fn run_pg_restore(
    service_file: &Path,
    dump_path: &Path,
    target_server_version_num: i32,
    archive_dump_version: &str,
) -> Result<(), ApiError> {
    let version = run_pg_tool_version("pg_restore").await?;
    let restore_major = pg_tool_major(&version)?;
    let archive_major = pg_tool_major(archive_dump_version)?;
    let target_major = target_server_version_num / 10_000;
    if restore_major < archive_major || restore_major < target_major {
        return Err(ApiError::conflict(
            "BACKUP_TOOL_UNSUPPORTED",
            "installed PostgreSQL restore tools are older than the target database",
        ));
    }
    let output = tokio::time::timeout(
        std::time::Duration::from_secs(6 * 60 * 60),
        tokio::process::Command::new("pg_restore")
            .arg("--exit-on-error")
            .arg("--single-transaction")
            .arg("--no-owner")
            .arg("--no-privileges")
            .arg("--dbname=service=atermius-backup")
            .arg(dump_path)
            .env("PGSERVICEFILE", service_file)
            .env_remove("PGPASSWORD")
            .env_remove("PGPASSFILE")
            .env_remove("PGHOST")
            .env_remove("PGPORT")
            .env_remove("PGDATABASE")
            .env_remove("PGUSER")
            .env_remove("PGSERVICE")
            .env_remove("PGOPTIONS")
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .status(),
    )
    .await
    .map_err(|_| ApiError::internal("PostgreSQL restore timed out"))?
    .map_err(|_| ApiError::internal("pg_restore could not be started"))?;
    if !output.success() {
        return Err(ApiError::conflict(
            "POSTGRESQL_RESTORE_FAILED",
            "PostgreSQL backup could not be restored into the isolated target",
        ));
    }
    Ok(())
}

pub(super) async fn run_pg_tool_version(program: &str) -> Result<String, ApiError> {
    let output = tokio::time::timeout(
        std::time::Duration::from_secs(10),
        tokio::process::Command::new(program)
            .arg("--version")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .output(),
    )
    .await
    .map_err(|_| ApiError::internal("PostgreSQL client version query timed out"))?
    .map_err(|_| ApiError::internal("required PostgreSQL client tools are unavailable"))?;
    if !output.status.success() {
        return Err(ApiError::internal(
            "required PostgreSQL client tools are unavailable",
        ));
    }
    let value = String::from_utf8(output.stdout)
        .map_err(|_| ApiError::internal("PostgreSQL client version is invalid"))?;
    let value = value.trim();
    if value.len() > 128 || !value.starts_with("pg_") {
        return Err(ApiError::internal("PostgreSQL client version is invalid"));
    }
    Ok(value.to_owned())
}

/// Returns only fixed capability names for the PostgreSQL admin UI. Every
/// capability is backed by the same readiness checks enforced again when the
/// job runs; connection URLs, archive paths, and tool errors never enter the
/// response.
pub(crate) async fn postgres_admin_supported_actions(state: &AppState) -> Vec<&'static str> {
    let mut actions = vec!["maintenance"];
    if !state.pg_sync_only {
        return actions;
    }
    let Some(pool) = state.pg_sync_pool.as_ref() else {
        return actions;
    };
    let Ok(Some(runtime)) = crate::pg_sync_runtime::PgSyncRuntimeConfig::from_env() else {
        return actions;
    };
    let schema_ready = sqlx::query_scalar::<_, bool>(
        "SELECT EXISTS(SELECT 1 FROM atermius_instance_schema WHERE singleton=1 AND schema_version=$1) \
         AND to_regclass($2) IS NOT NULL \
         AND to_regclass($3) IS NOT NULL \
         AND to_regclass($4) IS NOT NULL \
         AND to_regclass($5) IS NOT NULL \
         AND to_regclass($6) IS NOT NULL",
    )
    .bind(PG_BACKUP_SCHEMA_VERSION)
    .bind(format!("{}.backup_object_pins", runtime.schema))
    .bind(format!("{}.backup_object_pin_sets", runtime.schema))
    .bind(format!("{}.instance_backup_schedule", runtime.schema))
    .bind(format!("{}.instance_admin_jobs", runtime.schema))
    .bind(format!("{}.instance_backup_replications", runtime.schema))
    .fetch_one(pool)
    .await
    .unwrap_or(false);
    if !schema_ready {
        return actions;
    }
    // The shared ledger is sufficient for a safe status read even when this
    // node is not configured to create archives. Backup and restore remain
    // gated by the private storage/key settings below.
    actions.push("backup_status");
    // Replication status is backed by the shared PostgreSQL outbox and is
    // useful even when S3 is not configured; the response reports configured
    // as false without exposing node-local provider settings.
    actions.push("backup_replication");
    actions.push("backup_schedule");
    let target_url = std::env::var("ATERMIUS_PG_RESTORE_TARGET_URL")
        .ok()
        .filter(|value| !value.is_empty());
    if target_url.is_some() && restore_stage_archive_dir(&state.config).is_ok() {
        // Discard needs no backup key or dump/restore utilities.
        actions.push("restore_stage_discard");
    }
    let Ok(settings) = configured_backup_paths(&state.config) else {
        return actions;
    };
    let server_version_num: i32 =
        match sqlx::query_scalar("SELECT current_setting('server_version_num')::integer")
            .fetch_one(pool)
            .await
        {
            Ok(version) => version,
            Err(_) => return actions,
        };
    let Ok(dump_version) = run_pg_tool_version("pg_dump").await else {
        return actions;
    };
    let Ok(restore_version) = run_pg_tool_version("pg_restore").await else {
        return actions;
    };
    let (Ok(dump_major), Ok(restore_major)) = (
        pg_tool_major(&dump_version),
        pg_tool_major(&restore_version),
    ) else {
        return actions;
    };
    let server_major = server_version_num / 10_000;
    if dump_major < server_major || restore_major < dump_major {
        return actions;
    }

    actions.push("backup");
    if let Some(target_url) = target_url.filter(|_| {
        runtime.schema != "public"
            && runtime.schema != "information_schema"
            && runtime.schema != PG_RESTORE_CONTROL_SCHEMA
            && !runtime.schema.starts_with("pg_")
    }) && postgres_restore_target_ready(pool, &target_url).await
    {
        actions.push("restore");
        if crate::backup_replication::settings_configured(&state.config) {
            actions.push("restore_replica");
        }
    }
    // Keep the borrow/use explicit: resolving settings above also checks the
    // operator-owned archive directory and encryption key on every response.
    let _ = settings;
    actions
}

pub(super) async fn postgres_restore_target_ready(
    source_pool: &PgPool,
    database_url: &str,
) -> bool {
    let Ok(options) = PgConnectOptions::from_str(database_url) else {
        return false;
    };
    let target_pool = match tokio::time::timeout(
        std::time::Duration::from_secs(3),
        PgPoolOptions::new()
            .max_connections(1)
            .connect_with(options),
    )
    .await
    {
        Ok(Ok(pool)) => pool,
        _ => return false,
    };
    let result = async {
        let source_identity = sqlx::query(
            "SELECT current_database() AS database_name,inet_server_addr()::text AS server_address, \
                    inet_server_port() AS server_port,pg_postmaster_start_time() AS server_started",
        )
        .fetch_one(source_pool)
        .await
        .map_err(|_| ())?;
        let target_identity = sqlx::query(
            "SELECT current_database() AS database_name,inet_server_addr()::text AS server_address, \
                    inet_server_port() AS server_port,pg_postmaster_start_time() AS server_started, \
                    has_database_privilege(current_user,current_database(),'CREATE') AS can_create_database_objects, \
                    has_schema_privilege(current_user,'public','CREATE') AS can_create_public_objects, \
                    NOT EXISTS(SELECT 1 FROM pg_namespace WHERE nspname NOT IN ('public','information_schema') AND nspname !~ '^pg_') \
                      AND NOT EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace \
                                     WHERE n.nspname='public' AND c.relkind IN ('r','p','v','m','S','f')) AS is_empty",
        )
        .fetch_one(&target_pool)
        .await
        .map_err(|_| ())?;
        let same_database = source_identity.try_get::<String, _>("database_name").map_err(|_| ())?
            == target_identity.try_get::<String, _>("database_name").map_err(|_| ())?
            && source_identity.try_get::<Option<String>, _>("server_address").map_err(|_| ())?
                == target_identity.try_get::<Option<String>, _>("server_address").map_err(|_| ())?
            && source_identity.try_get::<Option<i32>, _>("server_port").map_err(|_| ())?
                == target_identity.try_get::<Option<i32>, _>("server_port").map_err(|_| ())?
            && source_identity.try_get::<chrono::DateTime<chrono::Utc>, _>("server_started").map_err(|_| ())?
                == target_identity.try_get::<chrono::DateTime<chrono::Utc>, _>("server_started").map_err(|_| ())?;
        let can_create: bool = target_identity.try_get("can_create_database_objects").map_err(|_| ())?;
        let can_create_public: bool = target_identity.try_get("can_create_public_objects").map_err(|_| ())?;
        let is_empty: bool = target_identity.try_get("is_empty").map_err(|_| ())?;
        Ok::<bool, ()>(!same_database && can_create && can_create_public && is_empty)
    }
    .await;
    target_pool.close().await;
    result.unwrap_or(false)
}

pub(super) fn pg_tool_major(version: &str) -> Result<i32, ApiError> {
    version
        .split_once(") ")
        .map(|(_, version)| version)
        .unwrap_or(version)
        .split_whitespace()
        .next()
        .and_then(|value| value.split('.').next())
        .and_then(|value| value.parse::<i32>().ok())
        .filter(|value| (9..=99).contains(value))
        .ok_or_else(|| ApiError::internal("PostgreSQL client version is invalid"))
}

pub(super) fn valid_pg_schema_identifier(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 63
        && value.bytes().enumerate().all(|(index, byte)| {
            byte == b'_' || (byte.is_ascii_alphanumeric() && (index > 0 || !byte.is_ascii_digit()))
        })
}

pub(super) async fn validate_pg_dump(dump_path: &Path) -> Result<(), ApiError> {
    let output = tokio::time::timeout(
        std::time::Duration::from_secs(10 * 60),
        tokio::process::Command::new("pg_restore")
            .arg("--list")
            .arg(dump_path)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .output(),
    )
    .await
    .map_err(|_| ApiError::internal("PostgreSQL backup archive validation timed out"))?
    .map_err(|_| ApiError::internal("required PostgreSQL restore tools are unavailable"))?;
    if !output.status.success() {
        return Err(ApiError::internal("PostgreSQL backup dump is invalid"));
    }
    Ok(())
}

pub(super) fn write_pg_service_config(database_url: &str, path: &Path) -> Result<(), ApiError> {
    let parsed = url::Url::parse(database_url)
        .map_err(|_| ApiError::internal("PostgreSQL backup connection settings are invalid"))?;
    if !matches!(parsed.scheme(), "postgres" | "postgresql") || parsed.fragment().is_some() {
        return Err(ApiError::internal(
            "PostgreSQL backup connection settings are invalid",
        ));
    }
    let database = percent_decode_url_component(parsed.path().trim_start_matches('/'))?;
    let username = percent_decode_url_component(parsed.username())?;
    if database.is_empty() {
        return Err(ApiError::internal(
            "PostgreSQL backup connection settings are invalid",
        ));
    }
    let mut values = std::collections::BTreeMap::new();
    // A hostless PostgreSQL URI intentionally selects libpq's default local
    // socket. Omit the field so pg_dump uses the same default as the service
    // connection rather than turning an empty host into an invalid value.
    if let Some(host) = parsed.host_str() {
        values.insert("host".to_owned(), host.to_owned());
    }
    values.insert("dbname".to_owned(), database);
    if !username.is_empty() {
        values.insert("user".to_owned(), username);
    }
    if let Some(port) = parsed.port() {
        values.insert("port".to_owned(), port.to_string());
    }
    if let Some(password) = parsed.password() {
        values.insert(
            "password".to_owned(),
            percent_decode_url_component(password)?,
        );
    }
    const ALLOWED_PARAMETERS: &[&str] = &[
        "application_name",
        "channel_binding",
        "connect_timeout",
        "gssencmode",
        "hostaddr",
        "keepalives",
        "keepalives_count",
        "keepalives_idle",
        "keepalives_interval",
        "options",
        "sslcert",
        "sslcrl",
        "sslcrldir",
        "sslkey",
        "sslmode",
        "sslrootcert",
        "target_session_attrs",
        "tcp_user_timeout",
    ];
    for (name, value) in parsed.query_pairs() {
        if !ALLOWED_PARAMETERS.contains(&name.as_ref()) {
            return Err(ApiError::internal(
                "PostgreSQL backup connection settings contain an unsupported option",
            ));
        }
        values.insert(name.into_owned(), value.into_owned());
    }
    let mut content = String::from("[atermius-backup]\n");
    for (name, value) in values {
        // libpq's service-file reader treats each line as a literal
        // `name=value` pair: unlike conninfo strings, single quotes and
        // backslashes do not escape service-file values. It also trims
        // trailing whitespace, so reject values that would be changed.
        if value.contains(['\n', '\r', '\0'])
            || value.chars().last().is_some_and(char::is_whitespace)
        {
            return Err(ApiError::internal(
                "PostgreSQL backup connection settings are invalid",
            ));
        }
        content.push_str(&name);
        content.push('=');
        content.push_str(&value);
        content.push('\n');
    }
    write_private_file(path, content.as_bytes())
}

fn percent_decode_url_component(value: &str) -> Result<String, ApiError> {
    let mut decoded = Vec::with_capacity(value.len());
    let bytes = value.as_bytes();
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' {
            if index + 2 >= bytes.len() {
                return Err(ApiError::internal(
                    "PostgreSQL backup connection settings are invalid",
                ));
            }
            let high = (bytes[index + 1] as char).to_digit(16);
            let low = (bytes[index + 2] as char).to_digit(16);
            let (Some(high), Some(low)) = (high, low) else {
                return Err(ApiError::internal(
                    "PostgreSQL backup connection settings are invalid",
                ));
            };
            decoded.push(((high << 4) | low) as u8);
            index += 3;
        } else {
            decoded.push(bytes[index]);
            index += 1;
        }
    }
    String::from_utf8(decoded)
        .map_err(|_| ApiError::internal("PostgreSQL backup connection settings are invalid"))
}
