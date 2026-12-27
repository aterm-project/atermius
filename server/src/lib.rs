//! Atermius ciphertext-only self-hosted sync server.
//!
//! The service deliberately has no vault decryption primitive or plaintext record API.

mod account;
mod account_names;
mod admin;
mod audit;
mod auth;
mod backup;
mod business;
mod backup_replication;
mod backup_status;
mod cli_device_login;
mod cloud;
mod cloud_orgs;
mod cloud_orgs_admin;
mod cloud_routes;
#[cfg(test)]
mod cloud_tests;
mod collaboration;
mod cloud_ssh;
mod host_activity;
mod instance_roles;
mod control;
// Per-account credential visibility and client-side Vault-key escrow (SQLite only).
mod credential_visibility;
#[cfg(test)]
mod credential_visibility_tests;
mod database;
mod database_encryption;
#[cfg(test)]
mod database_encryption_tests;
mod device_activity;
mod device_capabilities;
mod error;
mod instance_identity;
mod instance_capabilities;
mod maintenance_repository;
mod mfa;
mod mfa_key_rotation;
mod mobile_push;
mod network_protection;
mod notifications;
mod object_store;
mod online;
mod object_store_migration;
mod objects;
mod redaction_capabilities;
mod remote_contracts;
// Shared object transfer and bounded GC for the restricted PostgreSQL runtime.
mod pg_objects;
// Shared administrator maintenance jobs for the restricted PostgreSQL runtime.
mod pg_admin_jobs;
// Aggregate-only mobile push health snapshots for the restricted PG admin surface.
mod pg_admin_push_health;
// Shared, verifier-only PostgreSQL storage for future Prometheus admin routes.
#[allow(dead_code)]
mod pg_admin_metrics;
// Shared PostgreSQL ciphertext-backup replication outbox foundation.
#[allow(dead_code)]
mod pg_backup_replication;
// Aggregate-only instance administrator reads for the restricted PostgreSQL runtime.
mod pg_admin_overview;
// Read-only account and session projections for the restricted PG admin surface.
mod pg_admin_accounts;
// Username-bound account invitation management for the restricted PG admin surface.
mod pg_admin_invitations;
// Safe Vault inventory and transactional quota controls for the restricted PG admin surface.
mod pg_admin_vaults;
// Stable PostgreSQL audit reads use the sequence and lock contract from migration 0018.
mod pg_audit;
// Shared bounded history, snapshot-payload, and auth-bucket retention for PG.
mod pg_maintenance;
// Shared short-lived Vault presence leases for the restricted PostgreSQL runtime.
mod pg_presence;
// PostgreSQL sync mutation transactions are composed into PgSyncRepository.
mod pg_sync_commit;
// PostgreSQL bearer authentication and key lookup are selected only by the
// explicitly configured restricted sync-core runtime.
mod pg_sync_auth;
// Shared PostgreSQL auth-attempt counters are selected for allowed anonymous
// authentication routes in restricted sync-core mode.
mod pg_rate_limit;
// Password login and refresh for explicitly provisioned PostgreSQL accounts.
mod pg_auth_lifecycle;
// Shared PostgreSQL TOTP enrollment and login challenges.
mod pg_mfa;
// Shared PostgreSQL account bootstrap, registration, and invite issuance.
mod pg_account_onboarding;
// PostgreSQL account/Vault read projections needed to unlock the Web client.
mod pg_account_reads;
// Signed synchronous approval of additional PostgreSQL-backed devices.
mod pg_device_enrollment;
// Shared PostgreSQL signed capability updates and device revocation.
mod pg_device_lifecycle;
// PostgreSQL-backed mobile endpoint storage and leased sync-hint delivery.
mod pg_mobile_push;
// Shared PostgreSQL WebSocket invalidations with LISTEN/NOTIFY and poll fallback.
mod pg_notifications;
// Atomic PostgreSQL Vault creation for accounts using the shared runtime.
mod pg_vault_lifecycle;
// Device-bound PostgreSQL Vault invitation issuance and acceptance.
mod pg_vault_invitations;
// Atomic PostgreSQL Vault key rotation.
mod pg_vault_rotation;
// PostgreSQL Vault deletion requests, purge, and durable external-object GC.
mod pg_vault_deletion;
// PostgreSQL account deletion, shared-history key archives, and purge.
mod pg_account_deletion;
// Client-encrypted PostgreSQL account Recovery lifecycle.
mod pg_account_recovery;
mod pg_recovery_context;
mod pg_record_purge;
mod pg_record_redaction;
// Bounded automatic tombstone purge scanner, invoked by Maintenance only for
// records with explicit per-tombstone Vault Owner consent.
mod pg_record_auto_purge_scan;
mod pg_redaction_capabilities;
// Shared PostgreSQL SSH Relay tickets and connection leases.
mod pg_relay;
mod pg_sync_policy;
mod record_purge;
mod record_purge_actor;
// Bounded automatic tombstone purge scanner for the local SQLite runtime.
mod sqlite_auto_purge_scan;
// Shared secret loading/derivation used by the restricted sync-core runtime.
mod pg_runtime_keys;
#[cfg(test)]
mod pg_sync_core;
#[allow(dead_code)]
mod pg_sync_read;
// PostgreSQL conflict-feed paging is composed into PgSyncRepository.
#[allow(dead_code)]
mod pg_sync_conflict_read;
// PostgreSQL conflict creation/resolution are used only by the restricted
// sync-core runtime; lifecycle operations remain blocked there.
#[allow(dead_code)]
mod pg_sync_conflict_write;
// PostgreSQL revision/history reads are composed into the restricted
// sync-core runtime.
#[allow(dead_code)]
mod pg_sync_history_read;
// PostgreSQL snapshot create/read are composed into the restricted sync-core
// runtime.
#[allow(dead_code)]
mod pg_sync_snapshots;
// Composite PostgreSQL sync-trait adapter; the ordinary runtime still uses
// SQLite. An explicitly selected restricted sync-core runtime constructs it
// after schema and shared-key validation.
mod desktop;
mod desktop_sound;
mod pg_sync_repository;
mod pg_sync_runtime;
mod presence;
mod rate_limit;
mod recovery;
mod password_keyring;
mod relay;
// Remote access control and state planes (SQLite runtime only).
mod remote_access;
// Remote access data plane: links, frame pump and the desktop bridge.
mod remote_link;
#[cfg(test)]
mod vault_creation_interop_tests;
mod vault_managers;
#[cfg(test)]
mod vault_managers_tests;
mod workspace_admin;
mod secure_file;
mod security_policy;
mod share_gateway;
mod share_guest;
mod share_links;
mod sync;
mod sync_policy;
mod sync_repository;

mod config;
mod http_layer;
mod pg_scope;
mod wire_logging;

pub use config::{
    AuthRateLimits, BackupReplicationEnv, Config, DEFAULT_RELAY_MAX_CONNECTIONS_PER_USER,
    RETIRED_RELAY_ENV_VARS, retired_relay_env_vars_in_use,
};
pub(crate) use config::{
    DEFAULT_ACTIVE_RECOVERY_CHALLENGE_CAP, MAX_BACKUP_RETENTION_COUNT, VaultLimits,
};
#[cfg(test)]
use config::terminal_collaboration_enabled;
use http_layer::{
    api_cors_layer, apply_response_security_headers, make_http_request_span, request_id_context,
    spa_fallback,
};
use pg_scope::guard_pg_sync_scope;
#[cfg(test)]
use pg_scope::pg_sync_route_is_supported;
pub use wire_logging::{WIRE_LOG_CAPS, log_env_filter};

// Preserve the original tracing target for request spans after extraction.
const HTTP_LOG_TARGET: &str = module_path!();

use std::{
    collections::HashMap,
    fs::{File, OpenOptions},
    net::SocketAddr,
    path::PathBuf,
    sync::{Arc, Mutex},
    time::Duration,
};

use axum::{
    Router,
    http::{StatusCode, header::CONTENT_TYPE},
    middleware,
    response::{IntoResponse, Response},
    routing::{delete, get, post, put},
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use ed25519_dalek::SigningKey;
use ipnet::IpNet;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::Digest;
use sqlx::{
    PgPool, Row, Sqlite, SqlitePool, Transaction,
    sqlite::{SqliteJournalMode, SqlitePoolOptions},
};
use tokio::net::TcpListener;
use tokio::sync::Semaphore;
use tower_http::{limit::RequestBodyLimitLayer, trace::TraceLayer};
use uuid::Uuid;

pub use auth::{create_account_invitation, create_account_invitation_with_credential_visibility};
pub use backup::{
    BackupSummary, BackupVerification, PgRestoreStageActivationResult,
    PgRestoreStageRollbackFenceResult, RestoreResult, activate_pg_restore_stage, backup_instance,
    fence_pg_restore_stage_rollback, install_configured_admin_restore_stage,
    restore_instance_to_new_directory, restore_instance_with_runtime_policy_drift,
    verify_instance_backup,
};
pub use backup_status::{record_backup_failure, record_backup_success};
pub use database_encryption::{
    DatabaseCheckpointSummary, DatabaseEncryptSummary, DatabaseRekeySummary,
    checkpoint_database_offline, encrypt_database_offline, generate_database_key_file,
    import_database_key_file, rekey_database_offline,
};
pub use error::{ApiError, ErrorBody};
pub use instance_identity::rotate_instance_signing_key;
pub use mfa_key_rotation::{
    MfaKeyRotationSummary, rotate_mfa_seed_encryption_key,
    rotate_mfa_seed_encryption_key_for_selected_backend,
    rotate_mfa_seed_encryption_key_with_database_key,
};
pub use object_store_migration::run_object_store_migration;
pub use remote_contracts::RemoteAccessConfig;

#[derive(Clone)]
pub struct AppState {
    pub db: SqlitePool,
    pub(crate) sync_repository: Arc<dyn sync_repository::SyncRepository>,
    pub(crate) pg_sync_pool: Option<PgPool>,
    pub(crate) pg_relay_node_id: Uuid,
    pub(crate) pg_sync_auth: Option<pg_sync_auth::PgSyncAuthRepository>,
    pub(crate) pg_redaction_capabilities:
        Option<pg_redaction_capabilities::PgRedactionCapabilityRepository>,
    pub(crate) pg_auth_lifecycle: Option<pg_auth_lifecycle::PgAuthLifecycleRepository>,
    pub(crate) pg_mfa: Option<pg_mfa::PgMfaRepository>,
    pub(crate) pg_account_onboarding: Option<pg_account_onboarding::PgAccountOnboardingRepository>,
    pub(crate) pg_account_reads: Option<pg_account_reads::PgAccountReadsRepository>,
    pub(crate) pg_vault_deletion: Option<pg_vault_deletion::PgVaultDeletionRepository>,
    pub(crate) pg_account_deletion: Option<pg_account_deletion::PgAccountDeletionRepository>,
    pub(crate) pg_objects: Option<pg_objects::PgObjectRepository>,
    pub(crate) pg_mobile_push: Option<pg_mobile_push::PgMobilePushRepository>,
    pub(crate) pg_auth_rate_limits: Option<pg_rate_limit::PgAuthRateLimitRepository>,
    pub(crate) pg_sync_only: bool,
    pub(crate) online_enabled: bool,
    pub(crate) subscriptions: bool,
    pub(crate) maintenance_repository: Arc<dyn maintenance_repository::MaintenanceRepository>,
    pub instance: Arc<InstanceInfo>,
    pub signing_key: Arc<SigningKey>,
    pub cursor_key: Arc<[u8; 32]>,
    pub auth_rate_key: Arc<[u8; 32]>,
    pub dummy_login_verifier_hash: Arc<String>,
    /// Optional operator-held key used only to encrypt TOTP seeds at rest.
    /// It is intentionally not derived from or stored in the instance DB.
    pub mfa_encryption_key: Option<Arc<[u8; 32]>>,
    /// Operator-held SQLCipher key of the main database, when encryption at
    /// rest is enabled. Used to open restore stages prepared by this server.
    pub(crate) database_key: Option<Arc<database::DatabaseKey>>,
    pub(crate) database_encryption: database::DatabaseEncryption,
    pub(crate) object_store: object_store::ObjectStore,
    pub relay_connections: Arc<Mutex<HashMap<String, usize>>>,
    pub relay_connection_slots: Arc<Semaphore>,
    pub object_completion_slots: Arc<Semaphore>,
    pub(crate) device_trusted_proxies: Arc<Vec<IpNet>>,
    /// Remote access control and state planes. Configured from
    /// `ATERMIUS_REMOTE_ACCESS_*`; tests switch it with `set_config`.
    pub remote_access: Arc<remote_access::RemoteHub>,
    /// Remote access data plane (links and the server desktop bridge).
    pub remote_links: Arc<remote_link::LinkRegistry>,
    pub notification_connections: Arc<Mutex<HashMap<String, usize>>>,
    pub notification_connection_slots: Arc<Semaphore>,
    pub notification_query_slots: Arc<Semaphore>,
    pub(crate) pg_notification_hub: pg_notifications::PgNotificationHub,
    pub(crate) collaboration: collaboration::CollaborationState,
    pub(crate) cloud_ssh: cloud_ssh::CloudSshState,
    /// Organizations, temporary links and the trusted share gateway.
    pub(crate) cloud: Arc<cloud::CloudState>,
    pub maintenance_lock: Arc<tokio::sync::Mutex<()>>,
    pub(crate) vault_limits: VaultLimits,
    pub config: Arc<Config>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InstanceInfo {
    pub instance_id: String,
    pub server_space_id: String,
    pub generation: String,
    pub signing_public_key: String,
    pub signing_key_transitions: Vec<InstanceKeyTransition>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct InstanceKeyTransition {
    pub format: String,
    pub instance_id: String,
    pub from_public_key: String,
    pub to_public_key: String,
    pub issued_at: String,
    pub signature: String,
}

#[derive(Serialize)]
struct InstanceKeyTransitionPayload<'a> {
    format: &'static str,
    instance_id: &'a str,
    from_public_key: &'a str,
    to_public_key: &'a str,
    issued_at: &'a str,
}

#[derive(Debug, Serialize)]
pub struct InstanceResponse {
    pub instance_id: String,
    pub server_space_id: String,
    pub generation: String,
    pub signing_public_key: String,
    pub signing_key_transitions: Vec<InstanceKeyTransition>,
    pub protocol_version: u32,
    pub setup_required: bool,
    pub restore_retention_days: i64,
    pub capabilities: Vec<&'static str>,
    /// Pre-login notice for the registration screen. Present only when the
    /// `credential_visibility` capability is advertised (SQLite runtime).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credential_visibility_default: Option<&'static str>,
    pub limits: InstanceLimits,
}

#[derive(Debug, Serialize)]
pub struct InstanceLimits {
    pub max_object_bytes: i64,
    pub max_upload_chunk_bytes: usize,
    pub max_record_object_refs: usize,
    /// Effective number of revisions the server keeps per record.
    pub record_history_limit: i64,
}

pub async fn open_state(database_url: &str, config: Config) -> Result<AppState, ApiError> {
    let legacy_restore_retention_days = config.record_restore_retention_days;
    open_state_with_restore_policy(database_url, config, legacy_restore_retention_days).await
}

/// Opens a service database and freezes legacy delete deadlines using the
/// policy that was authoritative when the source database/archive was made.
/// Normal startup passes the current configured value; archive restore passes
/// the archived runtime policy instead.
pub(crate) async fn open_state_with_restore_policy(
    database_url: &str,
    config: Config,
    legacy_restore_retention_days: i64,
) -> Result<AppState, ApiError> {
    if !(1..=3650).contains(&legacy_restore_retention_days) {
        return Err(ApiError::internal(
            "legacy restore retention policy is outside the supported range",
        ));
    }
    let pg_sync_config = pg_sync_runtime::PgSyncRuntimeConfig::from_env()?;
    database::parse_sqlite_database_url(database_url)?;
    secure_file::create_private_data_dir(&config.data_dir)?;
    // A configured key must be valid before anything opens SQLite.
    let database_key = database::DatabaseKey::configured(&config)?;
    let options = database::main_sqlite_options(database_url, database_key.as_ref())?;
    // Detect the on-disk format before SQLite opens the file and before
    // migrations run, so a key/format mismatch never touches the file.
    database::reject_incomplete_encryption(options.get_filename())?;
    let database_encryption = database::startup_database_encryption(
        database::detect_database_file(options.get_filename())?,
        database_key.as_ref(),
    )?;
    // User attachment storage is opt-in and independent from the S3 archive
    // replica. Validate all static settings and credentials before opening the
    // service to requests.
    let object_store = object_store::ObjectStore::from_env(&config)?;
    let db = SqlitePoolOptions::new()
        .max_connections(8)
        .connect_with(
            options
                .create_if_missing(true)
                .foreign_keys(true)
                .journal_mode(SqliteJournalMode::Wal)
                .busy_timeout(std::time::Duration::from_secs(10)),
        )
        .await
        .map_err(|error| database::map_keyed_error(error, database_key.as_ref()))?;
    // Fail closed if this build cannot encrypt, and surface a wrong key as
    // DATABASE_KEY_INVALID before migrations run.
    database::require_cipher_support_pool(&db).await?;
    database::verify_keyed_pool(&db, database_key.as_ref()).await?;
    sqlx::migrate!("./migrations")
        .run(&db)
        .await
        .map_err(ApiError::internal)?;
    backfill_sqlite_restore_deadlines(&db, legacy_restore_retention_days).await?;
    relay::clear_legacy_relay_ticket_destinations(&db).await?;

    let (
        instance,
        signing_key,
        pg_sync_pool,
        pg_sync_auth,
        sync_repository,
        cursor_key,
        auth_rate_key,
    ) = if let Some(pg_config) = pg_sync_config {
        let pg_pool = pg_config
            .connect_with_restore_policy(legacy_restore_retention_days)
            .await?;
        let (instance, signing_key) = instance_identity::load_or_create_postgres(
            &pg_pool,
            &pg_config.instance_signing_key_file,
        )
        .await?;
        let runtime_keys = pg_runtime_keys::PgRuntimeKeys::load(
            &pg_config.auth_rate_limit_key_file,
            &signing_key,
        )?;
        let cursor_key = *runtime_keys.cursor_key();
        let auth_rate_key = *runtime_keys.auth_rate_key();
        let pg_auth = pg_sync_auth::PgSyncAuthRepository::new(pg_pool.clone());
        let repository = Arc::new(pg_sync_repository::PgSyncRepository::new(
            pg_pool.clone(),
            instance.clone(),
            Arc::new(signing_key.clone()),
        ));
        (
            instance,
            signing_key,
            Some(pg_pool),
            Some(pg_auth),
            repository as Arc<dyn sync_repository::SyncRepository>,
            cursor_key,
            auth_rate_key,
        )
    } else {
        let (instance, signing_key) =
            instance_identity::load_or_create(&db, &config.data_dir).await?;
        let auth_rate_key =
            secure_file::read_or_create_private_key(&config.data_dir.join("auth-rate-limit.key"))?;
        let mut cursor_key = [0_u8; 32];
        hkdf::Hkdf::<sha2::Sha256>::new(Some(b"atermius-instance"), signing_key.as_bytes())
            .expand(b"atermius/cursor-hmac/v1", &mut cursor_key)
            .map_err(ApiError::internal)?;
        (
            instance.clone(),
            signing_key.clone(),
            None,
            None,
            Arc::new(sync_repository::SqliteSyncRepository::new(
                db.clone(),
                instance.clone(),
                Arc::new(signing_key.clone()),
            )) as Arc<dyn sync_repository::SyncRepository>,
            cursor_key,
            auth_rate_key,
        )
    };
    object_store.validate_catalogue(&db).await?;
    let mfa_encryption_key = config
        .mfa_encryption_key_file
        .as_deref()
        .map(secure_file::read_private_key)
        .transpose()?
        .map(Arc::new);
    let pg_auth_rate_limits = pg_sync_pool.as_ref().map(|pool| {
        pg_rate_limit::PgAuthRateLimitRepository::new(
            pool.clone(),
            auth_rate_key,
            config.auth_rate_limits.clone(),
        )
    });
    let pg_auth_lifecycle = pg_sync_pool
        .as_ref()
        .map(|pool| pg_auth_lifecycle::PgAuthLifecycleRepository::new(pool.clone(), cursor_key));
    let pg_mfa = pg_sync_pool
        .as_ref()
        .map(|pool| pg_mfa::PgMfaRepository::new(pool.clone(), cursor_key));
    let vault_limits = VaultLimits::from_env();
    let pg_account_onboarding = pg_sync_pool.as_ref().map(|pool| {
        pg_account_onboarding::PgAccountOnboardingRepository::new(
            pool.clone(),
            cursor_key,
            instance.instance_id.clone(),
            config.audit_retention_days,
            vault_limits.max_vaults_per_user,
            vault_limits.max_members_per_vault,
        )
    });
    let pg_account_reads = pg_sync_pool
        .as_ref()
        .map(|pool| pg_account_reads::PgAccountReadsRepository::new(pool.clone()));
    let pg_vault_deletion = pg_sync_pool
        .as_ref()
        .map(|pool| pg_vault_deletion::PgVaultDeletionRepository::new(pool.clone()));
    let dummy_login_verifier_hash = auth::dummy_login_verifier_hash()?;
    let pg_account_deletion = pg_sync_pool.as_ref().map(|pool| {
        pg_account_deletion::PgAccountDeletionRepository::new(
            pool.clone(),
            cursor_key,
            auth_rate_key,
            dummy_login_verifier_hash.clone(),
        )
    });
    let pg_objects = pg_sync_pool.as_ref().map(|pool| {
        pg_objects::PgObjectRepository::new(pool.clone(), instance.instance_id.clone())
    });
    let pg_mobile_push = pg_sync_pool.as_ref().map(|pool| {
        pg_mobile_push::PgMobilePushRepository::new(pool.clone(), Arc::new(auth_rate_key))
    });
    if let Some(repository) = pg_objects.as_ref() {
        repository.validate_schema(&object_store).await?;
    }
    let pg_redaction_capabilities = pg_sync_pool
        .as_ref()
        .map(|pool| pg_redaction_capabilities::PgRedactionCapabilityRepository::new(pool.clone()));
    let cloud = cloud::CloudState::open(
        &db,
        &config,
        &signing_key,
        &instance.instance_id,
        pg_sync_pool.is_some(),
    )
    .await?;
    let remote_access = Arc::new(remote_access::RemoteHub::new(RemoteAccessConfig::from_env()));
    remote_access
        .attach(
            db.clone(),
            config.public_origin.clone(),
            pg_sync_pool.is_some(),
        )
        .await?;
    let remote_links = Arc::new(remote_link::LinkRegistry::new(
        remote_access.clone() as Arc<dyn remote_contracts::TargetRouter>,
        &config,
    ));
    remote_link::bridge_floor::init(
        &config,
        remote_contracts::TargetRouter::enabled(remote_access.as_ref())
            && remote_contracts::TargetRouter::config(remote_access.as_ref()).server_desktop,
    );
    {
        let links = Arc::downgrade(&remote_links);
        remote_access.set_link_decline_handler(move |decline| {
            if let Some(links) = links.upgrade() {
                links.declined(decline);
            }
        });
    }
    Ok(AppState {
        device_trusted_proxies: Arc::new(device_activity::trusted_proxies_from_env()),
        remote_access,
        remote_links,
        sync_repository,
        pg_sync_only: pg_sync_pool.is_some(),
        subscriptions: std::env::var("ATERMIUS_BUSINESS_SUBSCRIPTIONS").as_deref() == Ok("true"),
        online_enabled: pg_sync_pool.is_none()
            && std::env::var("ATERMIUS_ONLINE_ENABLED").as_deref() == Ok("true"),
        pg_sync_auth,
        pg_redaction_capabilities,
        pg_auth_lifecycle,
        pg_mfa,
        pg_account_onboarding,
        pg_account_reads,
        pg_vault_deletion,
        pg_account_deletion,
        pg_objects,
        pg_mobile_push,
        pg_auth_rate_limits,
        pg_sync_pool,
        pg_relay_node_id: Uuid::new_v4(),
        maintenance_repository: Arc::new(maintenance_repository::SqliteMaintenanceRepository::new(
            db.clone(),
        )),
        db,
        instance: Arc::new(instance),
        signing_key: Arc::new(signing_key),
        cursor_key: Arc::new(cursor_key),
        auth_rate_key: Arc::new(auth_rate_key),
        dummy_login_verifier_hash: Arc::new(dummy_login_verifier_hash),
        mfa_encryption_key,
        database_key: database_key.map(Arc::new),
        database_encryption,
        object_store,
        relay_connections: Arc::new(Mutex::new(HashMap::new())),
        relay_connection_slots: Arc::new(Semaphore::new(relay::MAX_GLOBAL_RELAY_CONNECTIONS)),
        // SQLite stores object payloads inline; serialize assembly to bound memory use.
        object_completion_slots: Arc::new(Semaphore::new(1)),
        notification_connections: Arc::new(Mutex::new(HashMap::new())),
        notification_connection_slots: Arc::new(Semaphore::new(
            notifications::MAX_GLOBAL_CONNECTIONS,
        )),
        notification_query_slots: Arc::new(Semaphore::new(notifications::MAX_GLOBAL_POLL_QUERIES)),
        pg_notification_hub: pg_notifications::PgNotificationHub::default(),
        collaboration: collaboration::CollaborationState::default(),
        cloud_ssh: cloud_ssh::CloudSshState::default(),
        cloud: Arc::new(cloud),
        maintenance_lock: Arc::new(tokio::sync::Mutex::new(())),
        vault_limits,
        config: Arc::new(config),
    })
}

async fn backfill_sqlite_restore_deadlines(
    db: &SqlitePool,
    retention_days: i64,
) -> Result<(), ApiError> {
    let mut tx = db.begin().await.map_err(ApiError::internal)?;
    loop {
        // Use bounded batches so an old database with a long delete history
        // does not require copying every tombstone into memory at startup.
        let rows = sqlx::query(
            "SELECT rowid,created_at FROM record_versions \
             WHERE operation='delete' AND restore_until IS NULL \
             ORDER BY rowid LIMIT 256",
        )
        .fetch_all(&mut *tx)
        .await
        .map_err(ApiError::internal)?;
        if rows.is_empty() {
            break;
        }
        for row in rows {
            let row_id: i64 = row.try_get("rowid").map_err(ApiError::internal)?;
            let created_at: String = row.try_get("created_at").map_err(ApiError::internal)?;
            let deleted_at = chrono::DateTime::parse_from_rfc3339(&created_at)
                .map_err(ApiError::internal)?
                .with_timezone(&chrono::Utc);
            let restore_until = (deleted_at + chrono::Duration::days(retention_days)).to_rfc3339();
            sqlx::query(
                "UPDATE record_versions SET restore_until=? \
                 WHERE rowid=? AND operation='delete' AND restore_until IS NULL",
            )
            .bind(restore_until)
            .bind(row_id)
            .execute(&mut *tx)
            .await
            .map_err(ApiError::internal)?;
        }
    }
    tx.commit().await.map_err(ApiError::internal)
}

/// Creates a fresh single-use bootstrap secret. Only the CLI prints this value.
pub async fn create_bootstrap_token(state: &AppState) -> Result<String, ApiError> {
    if let Some(repository) = state.pg_account_onboarding.as_ref() {
        return repository.create_bootstrap_token().await;
    }
    let users: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users")
        .fetch_one(&state.db)
        .await
        .map_err(ApiError::internal)?;
    let consumed: Option<String> =
        sqlx::query_scalar("SELECT setup_consumed_at FROM instance_meta WHERE id=1")
            .fetch_one(&state.db)
            .await
            .map_err(ApiError::internal)?;
    if users > 0 || consumed.is_some() {
        return Err(ApiError::conflict(
            "SETUP_CLOSED",
            "initial setup has already been completed",
        ));
    }
    let mut raw = [0_u8; 32];
    rand::thread_rng().fill_bytes(&mut raw);
    let token = URL_SAFE_NO_PAD.encode(raw);
    let hash = hex::encode(sha2::Sha256::digest(token.as_bytes()));
    sqlx::query("UPDATE instance_meta SET bootstrap_token_hash=? WHERE id=1")
        .bind(hash)
        .execute(&state.db)
        .await
        .map_err(ApiError::internal)?;
    Ok(token)
}

/// Changes the persisted rollback generation after restoring an older backup.
/// The caller must stop the server first; this is an offline operator action.
pub async fn recover_server_generation(state: &AppState) -> Result<String, ApiError> {
    let _runtime_lock = acquire_runtime_lock(&state.config.data_dir)?;
    let generation = Uuid::new_v4().to_string();
    let updated = sqlx::query("UPDATE instance_meta SET generation=? WHERE id=1")
        .bind(&generation)
        .execute(&state.db)
        .await
        .map_err(ApiError::internal)?;
    if updated.rows_affected() != 1 {
        return Err(ApiError::internal("instance metadata row is missing"));
    }
    Ok(generation)
}

pub(crate) fn acquire_runtime_lock(data_dir: &std::path::Path) -> Result<File, ApiError> {
    let path = data_dir.join("server.lock");
    let mut options = OpenOptions::new();
    options.create(true).truncate(false).read(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
    }
    let file = options.open(path).map_err(ApiError::internal)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))
            .map_err(ApiError::internal)?;
    }
    file.try_lock().map_err(|_| {
        ApiError::conflict(
            "SERVER_RUNNING",
            "the server data directory is locked by a running server process",
        )
    })?;
    Ok(file)
}

pub(crate) fn acquire_maintenance_run_lock(data_dir: &std::path::Path) -> Result<File, ApiError> {
    secure_file::secure_existing_data_dir(data_dir)?;
    let path = data_dir.join("maintenance.lock");
    let mut options = OpenOptions::new();
    options.create(true).truncate(false).read(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
    }
    let file = options.open(path).map_err(ApiError::internal)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))
            .map_err(ApiError::internal)?;
    }
    file.try_lock().map_err(|_| {
        ApiError::conflict(
            "MAINTENANCE_ALREADY_RUNNING",
            "maintenance is already running",
        )
    })?;
    Ok(file)
}

/// Acquires the process-local and interprocess exclusion shared by retention
/// maintenance and instance backups. This lock is intentionally held over the
/// complete operation, including sidecar persistence.
#[allow(dead_code)] // The identity fields are consumed by the dormant purge service entry.
pub(crate) struct InstanceMaintenanceGuard<'a> {
    _mutex_guard: tokio::sync::MutexGuard<'a, ()>,
    maintenance_lock: Arc<tokio::sync::Mutex<()>>,
    data_dir: PathBuf,
    _process_guard: File,
}

impl InstanceMaintenanceGuard<'_> {
    #[allow(dead_code)] // No production caller is wired before persistent purge opt-in exists.
    pub(crate) fn belongs_to(&self, state: &AppState) -> bool {
        Arc::ptr_eq(&self.maintenance_lock, &state.maintenance_lock)
            && self.data_dir == state.config.data_dir
    }
}

pub(crate) async fn acquire_instance_maintenance_lock(
    state: &AppState,
) -> Result<InstanceMaintenanceGuard<'_>, ApiError> {
    let mutex_guard = state.maintenance_lock.lock().await;
    let process_guard = acquire_maintenance_run_lock(&state.config.data_dir)?;
    Ok(InstanceMaintenanceGuard {
        _mutex_guard: mutex_guard,
        maintenance_lock: Arc::clone(&state.maintenance_lock),
        data_dir: state.config.data_dir.clone(),
        _process_guard: process_guard,
    })
}

/// The offline backup CLI and the online admin job use the same interprocess
/// lock as maintenance so they cannot snapshot while another fixed operation
/// is running.
pub async fn run_operator_backup(
    config: &Config,
    database_url: &str,
    archive_path: &std::path::Path,
    backup_key_path: &std::path::Path,
) -> Result<BackupSummary, ApiError> {
    let _process_guard = acquire_maintenance_run_lock(&config.data_dir)?;
    let result = backup_instance(config, database_url, archive_path, backup_key_path).await;
    match result {
        Ok(summary) => {
            record_backup_success(
                &config.data_dir,
                summary.migration_version,
                summary.archive_bytes,
            )?;
            Ok(summary)
        }
        Err(error) => {
            record_backup_failure(&config.data_dir)?;
            Err(error)
        }
    }
}

/// Runs the bounded retention and opted-in tombstone purge pass used by the
/// hourly and administrator Maintenance paths. Exposed to the local operator
/// CLI and tests.
pub async fn run_maintenance(state: &AppState) -> Result<(), ApiError> {
    if let Some(pool) = state.pg_sync_pool.as_ref() {
        let rate_limits = state
            .pg_auth_rate_limits
            .as_ref()
            .ok_or_else(|| ApiError::internal("PostgreSQL auth rate limits are unavailable"))?;
        // Retention can run beside service nodes, but it must hold the same
        // shared database lock as a node so an offline exclusive operation
        // (such as MFA key rotation) cannot start in the middle of the pass.
        let runtime_lock = pg_sync_runtime::acquire_server_lifetime_lock(pool).await?;
        let result = async {
            cli_device_login::prune(state).await?;
            network_protection::prune(state).await?;
            pg_maintenance::PgMaintenanceRepository::new(pool.clone())
                .run_one_pass(state.config.history_retention_days, rate_limits)
                .await?;

            let signer = pg_record_redaction::PgRedactionProofSigner::new(
                (*state.instance).clone(),
                state.signing_key.clone(),
            );
            let purge = pg_record_purge::PgRecordPurgeRepository::new(pool.clone(), signer);
            pg_record_auto_purge_scan::PgRecordAutoPurgeScanRepository::new(pool.clone(), purge)
                .scan_batch(32, 4, 300, state.config.object_gc_grace_seconds)
                .await?;
            pg_sync_policy::prune_excess_record_history(
                pool,
                state.config.record_history_limit,
                state.config.object_gc_grace_seconds,
            )
            .await?;
            Ok(())
        }
        .await;
        let release_result = runtime_lock.release().await;
        return match result {
            Err(error) => {
                let _ = release_result;
                Err(error)
            }
            Ok(()) => release_result,
        };
    }
    let _guard = acquire_instance_maintenance_lock(state).await?;
    cli_device_login::prune(state).await?;
    network_protection::prune(state).await?;
    let retention_count = state
        .config
        .validated_backup_retention_count()
        .map_err(ApiError::internal)?;
    if retention_count.is_some() {
        backup::validate_backup_retention_configuration(&state.config)?;
    }
    recovery::prune_challenges(
        state,
        chrono::Utc::now().timestamp(),
        recovery::RECOVERY_CHALLENGE_PRUNE_BATCHES_PER_MAINTENANCE,
    )
    .await?;
    auth::prune_account_invitations(
        state,
        chrono::Utc::now().timestamp(),
        auth::ACCOUNT_INVITATION_PRUNE_BATCHES_PER_MAINTENANCE,
    )
    .await?;
    sync::compact_expired_history(state).await?;
    sync_policy::prune_excess_record_history(state).await?;
    if let Some(retention_count) = retention_count {
        backup::prune_configured_admin_backups(state, retention_count).await?;
    }
    sqlite_auto_purge_scan::run_record_auto_purge_scan_sqlite(
        state,
        &_guard,
        sqlite_auto_purge_scan::RecordAutoPurgeScanLimits::default(),
    )
    .await?;
    Ok(())
}

pub async fn router(state: AppState) -> Router {
    let mut app = Router::new()
        .merge(workspace_admin::routes())
        .merge(security_policy::routes())
        .route("/health/live", get(health_live))
        .route("/health/ready", get(health_ready))
        .route("/api/v1/instance", get(instance_info))
        .route("/api/v1/openapi.yaml", get(openapi))
        .route("/api/v1/auth/prelogin", post(auth::prelogin))
        .route("/api/v1/auth/register", post(auth::register))
        .route("/api/v1/auth/login", post(auth::login))
        .merge(cli_device_login::routes())
        .merge(admin::password_reset::routes())
        .route("/api/v1/auth/password-device", post(auth::password_device))
        .route("/api/v1/auth/password-keyring", get(password_keyring::get).put(password_keyring::put).post(password_keyring::install))
        .route("/api/v1/auth/login/mfa", post(mfa::login))
        .route("/api/v1/auth/mfa", get(mfa::status))
        .route("/api/v1/auth/mfa/totp/setup", post(mfa::setup_totp))
        .route("/api/v1/auth/mfa/totp/confirm", post(mfa::confirm_totp))
        .route(
            "/api/v1/auth/mfa/recovery-codes",
            post(mfa::rotate_recovery_codes),
        )
        .route("/api/v1/auth/mfa/totp", delete(mfa::disable_totp))
        .route("/api/v1/auth/password-change", post(auth::change_password))
        .route(
            "/api/v1/auth/recovery",
            put(recovery::configure).delete(recovery::disable),
        )
        .route("/api/v1/auth/recovery/contexts", get(recovery::contexts))
        .route(
            "/api/v1/auth/recovery/key-envelopes",
            put(recovery::upload_key_envelopes),
        )
        .route("/api/v1/auth/recovery/start", post(recovery::start))
        .route("/api/v1/auth/recovery/inspect", post(recovery::inspect))
        .route("/api/v1/auth/recovery/complete", post(recovery::complete))
        .route("/api/v1/auth/refresh", post(auth::refresh))
        .route("/api/v1/auth/logout", post(auth::logout))
        .route("/api/v1/account/delete", post(account::delete_account))
        .route(
            "/api/v1/account/delete/cancel",
            post(account::cancel_account_deletion),
        )
        .route("/api/v1/me", get(auth::me))
        .route("/api/v1/admin/overview", get(admin::overview))
        .route("/api/v1/admin/push-health", get(admin::push_health))
        .route("/api/v1/admin/metrics", get(admin::metrics))
        .route(
            "/api/v1/admin/metrics-credential",
            get(admin::metrics_credential_status)
                .post(admin::rotate_metrics_credential)
                .delete(admin::revoke_metrics_credential),
        )
        .route("/api/v1/admin/backup-status", get(admin::backup_status))
        .route(
            "/api/v1/admin/backup-replication",
            get(admin::backup_replication_status),
        )
        .route(
            "/api/v1/admin/backup-replication/preflight",
            post(admin::backup_replication_preflight),
        )
        .route(
            "/api/v1/admin/backup-schedule",
            get(admin::get_backup_schedule).put(admin::update_backup_schedule),
        )
        .route(
            "/api/v1/admin/restore-sources",
            get(admin::list_restore_sources),
        )
        .route(
            "/api/v1/admin/restore-stages/{restore_job_id}/discard",
            post(admin::discard_restore_stage),
        )
        .route(
            "/api/v1/admin/jobs",
            get(admin::list_jobs).post(admin::create_job),
        )
        .route("/api/v1/admin/audit", get(audit::list_instance_admin_audit))
        .route("/api/v1/admin/accounts", get(admin::list_accounts))
        .route(
            "/api/v1/admin/account-invitations",
            get(admin::list_account_invitations).post(admin::create_account_invitation),
        )
        .route(
            "/api/v1/admin/account-invitations/{invitation_id}/revoke",
            post(admin::revoke_account_invitation),
        )
        .route(
            "/api/v1/admin/accounts/{user_id}/status",
            put(admin::update_account_status),
        )
        .route(
            "/api/v1/admin/accounts/{user_id}/sessions",
            get(admin::list_account_sessions),
        )
        .route(
            "/api/v1/admin/accounts/{user_id}/sessions/revoke",
            post(admin::revoke_account_sessions),
        )
        .route(
            "/api/v1/admin/accounts/{user_id}/sessions/{session_id}/revoke",
            post(admin::revoke_account_session),
        )
        .route("/api/v1/admin/vaults", get(admin::list_vaults))
        .route(
            "/api/v1/admin/vaults/{vault_id}/quota",
            put(admin::update_vault_quota),
        )
        .route(
            "/api/v1/devices",
            get(auth::list_devices).post(auth::register_device),
        )
        .route(
            "/api/v1/devices/capabilities",
            put(device_capabilities::put_device_capability_report),
        )
        .route(
            "/api/v1/devices/redaction-capabilities",
            put(redaction_capabilities::put_device_redaction_capability_report),
        )
        .route("/api/v1/devices/{id}/revoke", post(auth::revoke_device))
        .route("/api/v1/devices/activity", put(device_activity::report))
        .route(
            "/api/v1/devices/{id}/sign-out",
            post(device_activity::sign_out),
        )
        .route(
            "/api/v1/vaults",
            get(control::list_vaults).post(control::create_vault),
        )
        .route(
            "/api/v1/vaults/{vault_id}/members",
            get(control::list_members),
        )
        .route(
            "/api/v1/vaults/{vault_id}/presence",
            get(presence::list).post(presence::heartbeat),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions",
            post(collaboration::terminal_offers::create),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-offers",
            get(collaboration::terminal_offers::list_offers)
                .put(collaboration::terminal_offers::put_offers),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-offers/{session_id}/join-requests",
            post(collaboration::terminal_offers::request_join),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-offers/{session_id}/join-requests/{request_id}",
            get(collaboration::terminal_offers::join_status)
                .delete(collaboration::terminal_offers::withdraw_join),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-offers/{session_id}/join-requests/{request_id}/deny",
            post(collaboration::terminal_offers::deny_join),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}/observers",
            post(collaboration::terminal_offers::add_observer),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}/control-requests",
            post(collaboration::terminal_offers::request_control),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}/control-requests/{request_id}",
            delete(collaboration::terminal_offers::withdraw_control),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}/control-requests/{request_id}/deny",
            post(collaboration::terminal_offers::deny_control),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}/ticket",
            post(collaboration::issue_observer_ticket),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}/controller-lease",
            post(collaboration::grant_controller_lease)
                .delete(collaboration::revoke_controller_lease),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}/controller-lease/ticket",
            post(collaboration::issue_controller_ticket),
        )
        .route(
            "/api/v1/vaults/{vault_id}/terminal-sessions/{session_id}",
            delete(collaboration::stop_session),
        )
        .route(
            "/api/v1/vaults/{vault_id}/devices",
            get(control::vault_devices),
        )
        .route(
            "/api/v1/vaults/{vault_id}/invitations",
            post(control::create_invitation),
        )
        .route(
            "/api/v1/invitations/accept",
            post(control::accept_invitation),
        )
        .route(
            "/api/v1/vaults/{vault_id}/membership",
            get(control::membership),
        )
        .route(
            "/api/v1/vaults/{vault_id}/keys/rotate",
            post(control::rotate_key),
        )
        .route(
            "/api/v1/vaults/{vault_id}/ownership/transfer",
            post(control::transfer_ownership),
        )
        .route(
            "/api/v1/vaults/{vault_id}/succession",
            post(control::succeed_owner),
        )
        .route(
            "/api/v1/vaults/{vault_id}/managers",
            get(vault_managers::get_managers).put(vault_managers::put_managers),
        )
        .route(
            "/api/v1/devices/membership-roles",
            put(vault_managers::put_device_report),
        )
        .route("/api/v1/vaults/{vault_id}", delete(control::delete_vault))
        .route(
            "/api/v1/vaults/{vault_id}/deletion/cancel",
            post(control::cancel_vault_deletion),
        )
        .route("/api/v1/vaults/{vault_id}/sync/push", post(sync::push))
        .route(
            "/api/v1/vaults/{vault_id}/records/{record_id}/purge",
            post(sync::purge_record),
        )
        .route(
            "/api/v1/vaults/{vault_id}/records/{record_id}/automatic-purge",
            put(sync::update_automatic_purge_policy),
        )
        .route(
            "/api/v1/vaults/{vault_id}/changes",
            get(sync::changes)
                .route_layer(axum::middleware::from_fn(sync::guard_sync_query_length)),
        )
        .route(
            "/api/v1/vaults/{vault_id}/snapshots",
            post(sync::create_snapshot),
        )
        .route(
            "/api/v1/snapshots/{snapshot_id}",
            get(sync::get_snapshot)
                .route_layer(axum::middleware::from_fn(sync::guard_sync_query_length)),
        )
        .route(
            "/api/v1/vaults/{vault_id}/revisions/{revision_id}",
            get(sync::get_revision),
        )
        .route(
            "/api/v1/vaults/{vault_id}/records/{record_id}/revisions",
            get(sync::record_revisions),
        )
        .route(
            "/api/v1/vaults/{vault_id}/revisions",
            get(sync::revision_history)
                .route_layer(axum::middleware::from_fn(sync::guard_sync_query_length)),
        )
        .route(
            "/api/v1/vaults/{vault_id}/conflicts",
            get(sync::conflict_history)
                .route_layer(axum::middleware::from_fn(sync::guard_sync_query_length))
                .post(sync::create_conflict),
        )
        .route(
            "/api/v1/vaults/{vault_id}/conflict-changes",
            get(sync::conflict_changes)
                .route_layer(axum::middleware::from_fn(sync::guard_sync_query_length)),
        )
        .route(
            "/api/v1/vaults/{vault_id}/conflicts/{conflict_id}/resolve",
            post(sync::resolve_conflict),
        )
        .route(
            "/api/v1/vaults/{vault_id}/uploads/init",
            post(objects::init_upload),
        )
        .route(
            "/api/v1/uploads/{upload_id}/chunks/{index}",
            put(objects::put_chunk),
        )
        .route(
            "/api/v1/uploads/{upload_id}/complete",
            post(objects::complete_upload),
        )
        .route(
            "/api/v1/vaults/{vault_id}/objects/{object_id}",
            get(objects::get_object),
        )
        .route("/relay/v1/connect", get(relay::connect))
        .route("/desktop/v1/connect", get(relay::connect_desktop))
        .route(
            "/api/v1/notifications/tickets",
            post(notifications::create_ticket),
        )
        .route(
            "/api/v1/notifications/push-endpoints/{device_id}",
            put(mobile_push::register_endpoint),
        )
        .route(
            "/api/v1/notifications/push-endpoints/{device_id}/{provider}",
            delete(mobile_push::delete_endpoint),
        )
        .route("/api/v1/notifications", get(notifications::connect))
        .route("/collaboration/v1/connect", get(collaboration::connect))
        .route("/api/v1/remote/devices", get(remote_access::api::list_devices))
        .route(
            "/api/v1/remote/control-tickets",
            post(remote_access::api::create_control_ticket),
        )
        .route("/remote/v1/control", get(remote_access::control::connect))
        .route(
            "/api/v1/remote/links",
            get(remote_link::api::list_links).post(remote_link::api::create_link),
        )
        .route(
            "/api/v1/remote/links/{link_id}",
            delete(remote_link::api::delete_link),
        )
        .route(
            "/api/v1/remote/desktop-tickets",
            post(remote_link::api::create_desktop_ticket),
        )
        .route("/remote/v1/link", get(remote_link::connect))
        .route("/remote/v1/desktop", get(remote_link::connect_desktop))
        .route("/api/v1/relay/tickets", post(relay::create_ticket))
        .route("/api/v1/audit", get(audit::list_audit))
        .fallback(spa_fallback);
    if state.pg_sync_only {
        app = app
            .route(
                "/api/v1/admin/sync-policy",
                get(pg_sync_policy::get_admin_policy).put(pg_sync_policy::update_admin_policy),
            );
    } else {
        if state.online_enabled {
            app = business::routes(online::routes(app));
        }
        app = cloud_routes::register(app);
        app = credential_visibility::routes(app);
        app = app
            .route(
                "/api/v1/admin/sync-policy",
                get(sync_policy::get_admin_policy).put(sync_policy::update_admin_policy),
            );
    }
    if business::access::enabled(&state) {
        app = app.route_layer(middleware::from_fn_with_state(state.clone(), business::access::gate));
    }
    let mut app = app.with_state::<()>(state.clone());
    app = app.layer(RequestBodyLimitLayer::new(state.config.max_request_bytes));
    app = app.layer(middleware::from_fn_with_state(
        state.clone(),
        guard_pg_sync_scope,
    ));
    app = app.layer(middleware::from_fn_with_state(
        state.clone(),
        network_protection::guard,
    ));
    // Browser clients may use a separately hosted Web origin. Keep CORS
    // restricted to the configured exact origin and explicitly allow the
    // authenticated capability marker plus bounded object/range headers.
    if let Some(cors) = api_cors_layer(state.config.public_origin.as_deref()) {
        app = app.layer(cors);
    }
    app.layer(
        TraceLayer::new_for_http()
            .make_span_with(make_http_request_span)
            .on_failure(|_failure, latency: Duration, span: &tracing::Span| {
                // Do not emit tower-http's formatted error: transport and
                // downstream errors may contain caller-controlled details.
                tracing::error!(
                    parent: span,
                    latency_ms = latency.as_millis() as u64,
                    error_category = "transport_or_server",
                    "HTTP request failed"
                );
            }),
    )
    .layer(middleware::from_fn(apply_response_security_headers))
    .layer(middleware::from_fn(request_id_context))
}

/// Opens and serves the configured instance while holding the runtime lock
/// before SQLite is opened. Offline data operations use the same lock, so a
/// new server process cannot inspect or mutate the database during them.
pub async fn serve_from_config(
    database_url: &str,
    config: Config,
    address: SocketAddr,
) -> Result<(), ApiError> {
    secure_file::create_private_data_dir(&config.data_dir)?;
    let runtime_lock = acquire_runtime_lock(&config.data_dir)?;
    let state = open_state(database_url, config).await?;
    serve_with_runtime_lock(state, address, runtime_lock).await
}

pub async fn serve(state: AppState, address: SocketAddr) -> Result<(), ApiError> {
    let runtime_lock = acquire_runtime_lock(&state.config.data_dir)?;
    serve_with_runtime_lock(state, address, runtime_lock).await
}

async fn serve_with_runtime_lock(
    state: AppState,
    address: SocketAddr,
    _runtime_lock: File,
) -> Result<(), ApiError> {
    if state.database_encryption == database::DatabaseEncryption::Disabled {
        tracing::warn!(
            "instance database encryption at rest is disabled; configure ATERMIUS_DATABASE_KEY_FILE and run `atermius-server database-encrypt` (see docs/runbooks/database-encryption.md)"
        );
    }
    if state.pg_sync_only {
        // Backup and replica restore use the shared PostgreSQL job/outbox
        // state. Validate node-local provider settings before serving.
        backup_replication::validate_startup_configuration(&state.config)?;
        // The PG sync-core runtime intentionally does not start SQLite admin,
        // backup, or collaboration workers. PostgreSQL object reservations
        // and GC use shared row-locked repositories; the bounded maintenance
        // action and PostgreSQL notification listener use their PG workers.
        let pg_pool = state
            .pg_sync_pool
            .as_ref()
            .ok_or_else(|| ApiError::internal("PostgreSQL sync pool is unavailable"))?;
        let mut pg_runtime_lock = pg_sync_runtime::acquire_server_lifetime_lock(pg_pool).await?;
        // Try LISTEN before exposing a listening socket. If that bounded
        // attempt fails, WebSocket snapshot polling remains active while the
        // background listener retries. Sockets reauthorize from current state
        // before sending metadata after every wake.
        let notification_listener = pg_notifications::PgNotificationListener::start(
            pg_pool.clone(),
            state.pg_notification_hub.clone(),
        )
        .await;
        // Do not expose a listening socket while an offline exclusive
        // operation owns the database coordination lock. In particular, the
        // process must not accept TCP connections into a backlog before it is
        // safe to serve requests against PostgreSQL.
        let listener = match TcpListener::bind(address).await {
            Ok(listener) => listener,
            Err(error) => {
                notification_listener.shutdown().await;
                let _ = pg_runtime_lock.release().await;
                return Err(ApiError::internal(error));
            }
        };
        pg_admin_jobs::start_worker(state.clone());
        if let Some(repository) = state.pg_account_onboarding.clone() {
            tokio::spawn(async move {
                let mut interval = tokio::time::interval(std::time::Duration::from_secs(60 * 60));
                loop {
                    interval.tick().await;
                    if let Err(error) = repository.prune_invitation_history().await {
                        tracing::warn!(error = %error, "PostgreSQL invitation history cleanup failed");
                    }
                }
            });
        }
        let maintenance_state = state.clone();
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(std::time::Duration::from_secs(60 * 60));
            interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            loop {
                interval.tick().await;
                if let Err(error) = run_maintenance(&maintenance_state).await {
                    tracing::warn!(
                        error_code = %error.body.code,
                        "PostgreSQL retention maintenance failed"
                    );
                }
            }
        });
        if let Some(repository) = state.pg_vault_deletion.clone() {
            let object_store = state.object_store.clone();
            let object_repository = state.pg_objects.clone();
            let retention_days = state.config.audit_retention_days;
            let account_deletion = state.pg_account_deletion.clone();
            let account_recovery = pg_account_recovery::from_state(&state);
            tokio::spawn(async move {
                let mut interval = tokio::time::interval(std::time::Duration::from_secs(10));
                interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                loop {
                    interval.tick().await;
                    let now = chrono::Utc::now().timestamp();
                    if let Some(account_deletion) = account_deletion.as_ref() {
                        if let Err(error) = account_deletion
                            .purge_due_account_deletions(now, retention_days)
                            .await
                        {
                            tracing::warn!(
                                error_code = %error.body.code,
                                "PostgreSQL due account deletion cleanup failed"
                            );
                        }
                    }
                    if let Some(account_recovery) = account_recovery.as_ref() {
                        if let Err(error) = account_recovery.prune_challenges(now).await {
                            tracing::warn!(
                                error_code = %error.body.code,
                                "PostgreSQL Recovery challenge cleanup failed"
                            );
                        }
                    }
                    if let Err(error) = repository
                        .purge_due_vault_deletions(now, retention_days)
                        .await
                    {
                        tracing::warn!(
                            error_code = %error.body.code,
                            "PostgreSQL due Vault deletion cleanup failed"
                        );
                    }
                    if let Some(object_repository) = object_repository.as_ref() {
                        if let Err(error) = object_repository.cleanup_expired_backup_pins(100).await
                        {
                            tracing::warn!(
                                error_code = %error.body.code,
                                "PostgreSQL expired backup object pin cleanup failed"
                            );
                        }
                        if let Err(error) = object_repository.prune_expired_uploads(now, 100).await
                        {
                            tracing::warn!(
                                error_code = %error.body.code,
                                "PostgreSQL expired object upload cleanup failed"
                            );
                        }
                        if let Err(error) = object_repository.collect_due_objects(now, 100).await {
                            tracing::warn!(
                                error_code = %error.body.code,
                                "PostgreSQL object garbage collection failed"
                            );
                        }
                    }
                    if let Err(error) = repository
                        .drain_object_delete_queue(&object_store, now, 32)
                        .await
                    {
                        tracing::warn!(
                            error_code = %error.body.code,
                            "PostgreSQL external object deletion queue drain failed"
                        );
                    }
                }
            });
        }
        if backup_replication::replication_requested(&state.config) {
            let replication_state = state.clone();
            let replication_repository =
                pg_backup_replication::PgBackupReplicationRepository::new(pg_pool.clone());
            tokio::spawn(async move {
                let mut interval = tokio::time::interval(std::time::Duration::from_secs(
                    backup_replication::REPLICATION_POLL_SECONDS,
                ));
                interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                loop {
                    interval.tick().await;
                    if let Err(error) = backup_replication::run_one_pg_due(
                        &replication_state,
                        &replication_repository,
                    )
                    .await
                    {
                        tracing::warn!(
                            error_code = %error.body.code,
                            "PostgreSQL encrypted backup replication worker iteration failed"
                        );
                    }
                }
            });
        }
        let server = axum::serve(
            listener,
            router(state)
                .await
                .into_make_service_with_connect_info::<SocketAddr>(),
        );
        let outcome = tokio::select! {
            result = server => Ok(result),
            lost = pg_runtime_lock.wait_until_lost() => {
                let error = match lost {
                    Err(error) => error,
                    Ok(()) => ApiError::internal("PostgreSQL runtime coordination lock was lost"),
                };
                tracing::error!(error_code = %error.body.code, "PostgreSQL runtime coordination lock lost; stopping service");
                Err(error)
            }
        };
        notification_listener.shutdown().await;
        return match outcome {
            Ok(result) => {
                pg_runtime_lock.release().await?;
                result.map_err(ApiError::internal)
            }
            Err(error) => {
                let _ = pg_runtime_lock.release().await;
                Err(error)
            }
        };
    }
    backup::validate_backup_retention_configuration(&state.config)?;
    backup_replication::validate_startup_configuration(&state.config)?;
    backup::validate_backup_schedule_configuration(&state).await?;
    admin::recover_interrupted_jobs(&state).await?;
    backup::recover_interrupted_scheduled_backup_runs(&state).await?;
    backup_replication::recover_interrupted(&state).await?;
    let listener = TcpListener::bind(address)
        .await
        .map_err(ApiError::internal)?;
    let maintenance_state = state.clone();
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_secs(60 * 60));
        loop {
            interval.tick().await;
            if let Err(error) = run_maintenance(&maintenance_state).await {
                tracing::warn!(error = %error, "database maintenance failed");
            }
        }
    });
    let scheduled_backup_state = state.clone();
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(std::time::Duration::from_secs(
            backup::SCHEDULED_BACKUP_POLL_SECONDS,
        ));
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            interval.tick().await;
            if let Err(error) = backup::run_due_scheduled_backup(&scheduled_backup_state).await {
                tracing::warn!(error = %error, "scheduled backup run failed");
            }
        }
    });
    if backup_replication::replication_requested(&state.config) {
        let replication_state = state.clone();
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(std::time::Duration::from_secs(
                backup_replication::REPLICATION_POLL_SECONDS,
            ));
            interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            loop {
                interval.tick().await;
                if let Err(error) = backup_replication::run_one_due(&replication_state).await {
                    tracing::warn!(
                        error_code = %error.body.code,
                        "encrypted backup replication worker iteration failed"
                    );
                }
            }
        });
    }
    if let Some(repository) = state.pg_mobile_push.clone() {
        repository.start_worker(mobile_push::configured_provider());
    } else {
        mobile_push::start_worker(state.clone(), mobile_push::configured_provider());
    }
    if state.online_enabled {
        business::start(state.clone()).await?;
    }
    axum::serve(
        listener,
        router(state)
            .await
            .into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await
    .map_err(ApiError::internal)
}

async fn health_live() -> axum::Json<serde_json::Value> {
    axum::Json(serde_json::json!({"status":"ok"}))
}

async fn health_ready(
    axum::extract::State(state): axum::extract::State<AppState>,
) -> Result<axum::Json<serde_json::Value>, ApiError> {
    if let Some(pg_pool) = state.pg_sync_pool.as_ref() {
        sqlx::query("SELECT 1")
            .execute(pg_pool)
            .await
            .map_err(ApiError::internal)?;
    } else {
        sqlx::query("SELECT 1")
            .execute(&state.db)
            .await
            .map_err(ApiError::internal)?;
    }
    Ok(axum::Json(serde_json::json!({"status":"ready"})))
}

async fn instance_info(
    axum::extract::State(state): axum::extract::State<AppState>,
) -> Result<axum::Json<InstanceResponse>, ApiError> {
    let count: i64 = if let Some(pg_pool) = state.pg_sync_pool.as_ref() {
        sqlx::query_scalar("SELECT COUNT(*) FROM users")
            .fetch_one(pg_pool)
            .await
            .map_err(ApiError::internal)?
    } else {
        sqlx::query_scalar("SELECT COUNT(*) FROM users")
            .fetch_one(&state.db)
            .await
            .map_err(ApiError::internal)?
    };
    let setup_required = if let Some(repository) = state.pg_account_onboarding.as_ref() {
        repository.setup_required().await?
    } else {
        count == 0
    };
    let credential_visibility_default =
        credential_visibility::public_instance_default(&state).await?;
    let record_history_limit = sync_policy::effective_record_history_limit(&state).await?;
    Ok(axum::Json(InstanceResponse {
        instance_id: state.instance.instance_id.clone(),
        server_space_id: state.instance.server_space_id.clone(),
        generation: state.instance.generation.clone(),
        signing_public_key: state.instance.signing_public_key.clone(),
        signing_key_transitions: state.instance.signing_key_transitions.clone(),
        protocol_version: 1,
        setup_required,
        restore_retention_days: state.config.record_restore_retention_days,
        capabilities: instance_capabilities::advertised(&state, credential_visibility_default.is_some()),
        credential_visibility_default,
        limits: InstanceLimits {
            max_object_bytes: state.config.max_object_bytes,
            max_upload_chunk_bytes: objects::CHUNK_SIZE_BYTES,
            max_record_object_refs: sync::MAX_OBJECT_REFS,
            record_history_limit,
        },
    }))
}

async fn openapi() -> Response {
    (
        StatusCode::OK,
        [(CONTENT_TYPE, "application/yaml; charset=utf-8")],
        include_str!("../openapi.yaml"),
    )
        .into_response()
}

pub(crate) fn now() -> chrono::DateTime<chrono::Utc> {
    chrono::Utc::now()
}
pub(crate) fn now_rfc3339() -> String {
    now().to_rfc3339()
}
pub(crate) fn sha256_hex(data: &[u8]) -> String {
    hex::encode(sha2::Sha256::digest(data))
}
pub(crate) fn is_canonical_uuid(value: &str) -> bool {
    Uuid::parse_str(value).is_ok_and(|id| id.to_string() == value)
}
pub(crate) fn jcs<T: Serialize>(value: &T) -> Result<Vec<u8>, ApiError> {
    serde_jcs::to_vec(value).map_err(|_| ApiError::invalid_envelope("invalid JSON envelope"))
}

pub(crate) async fn current_user(
    state: &AppState,
    headers: &axum::http::HeaderMap,
) -> Result<auth::AuthUser, ApiError> {
    auth::authenticate(state, headers).await
}

/// Authenticates a request through the backend that owns the Vault sync
/// ledger. The SQLite path remains the default; PostgreSQL sync mode never
/// consults the node-local SQLite account tables for sync principals.
pub(crate) async fn current_sync_user(
    state: &AppState,
    headers: &axum::http::HeaderMap,
) -> Result<auth::AuthUser, ApiError> {
    let Some(pg_auth) = state.pg_sync_auth.as_ref() else {
        return auth::authenticate(state, headers).await;
    };
    let token = auth::bearer_token(headers)?;
    pg_auth
        .authenticate_token_with_markers(
            token,
            auth::declares_record_schema2(headers),
            auth::declares_sync_redaction_v1(headers),
        )
        .await
}

pub(crate) async fn require_vault(
    state: &AppState,
    user_id: &str,
    vault_id: &str,
    write: bool,
) -> Result<(String, i64, i64), ApiError> {
    if let Some(pg_pool) = state.pg_sync_pool.as_ref() {
        let row = sqlx::query(
            "SELECT vm.role,v.active_epoch,v.membership_version,v.state \
             FROM vaults v \
             JOIN vault_members vm ON vm.vault_id=v.vault_id \
             JOIN users u ON u.user_id=vm.user_id \
             WHERE v.vault_id=$1 AND vm.user_id=$2 AND vm.state='active' \
               AND v.state IN ('active','deleting') AND u.status='active'",
        )
        .bind(vault_id)
        .bind(user_id)
        .fetch_optional(pg_pool)
        .await
        .map_err(ApiError::internal)?;
        let Some(row) = row else {
            return Err(ApiError::not_found());
        };
        use sqlx::Row;
        let role: String = row.try_get("role").map_err(ApiError::internal)?;
        let active_epoch: i64 = row.try_get("active_epoch").map_err(ApiError::internal)?;
        let membership_version: i64 = row
            .try_get("membership_version")
            .map_err(ApiError::internal)?;
        let status: String = row.try_get("state").map_err(ApiError::internal)?;
        if write && status == "deleting" {
            return Err(ApiError::vault_deletion_pending());
        }
        if write && role == "viewer" {
            return Err(ApiError::forbidden("VAULT_READ_ONLY", "vault is read-only"));
        }
        return Ok((role, active_epoch, membership_version));
    }
    let row = sqlx::query_as::<_, (String, i64, i64, String)>(
        "SELECT CASE WHEN vm.role='editor' AND EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='viewer') THEN 'viewer' ELSE vm.role END AS role,v.active_epoch,v.membership_version,v.state FROM vaults v JOIN vault_members vm ON vm.vault_id=v.vault_id JOIN users u ON u.user_id=vm.user_id WHERE v.vault_id=? AND vm.user_id=? AND vm.state='active' AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='none') AND u.status='active'",
    ).bind(vault_id).bind(user_id).fetch_optional(&state.db).await.map_err(ApiError::internal)?;
    let Some((role, epoch, membership_version, status)) = row else {
        // Keep foreign vault IDs indistinguishable from absent IDs.
        return Err(ApiError::not_found());
    };
    if write && status == "deleting" {
        return Err(ApiError::vault_deletion_pending());
    }
    if write && role == "viewer" {
        return Err(ApiError::forbidden("VAULT_READ_ONLY", "vault is read-only"));
    }
    Ok((role, epoch, membership_version))
}

/// Rechecks account status after acquiring SQLite's writer lock. This fences
/// in-flight writes behind a concurrent account deletion.
pub(crate) async fn require_active_account_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: &str,
) -> Result<(), ApiError> {
    let status: Option<String> = sqlx::query_scalar("SELECT status FROM users WHERE user_id=?")
        .bind(user_id)
        .fetch_optional(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    if status.as_deref() == Some("active") {
        Ok(())
    } else {
        Err(ApiError::unauthorized())
    }
}

/// Reserves SQLite's writer before rechecking the authenticated principal.
/// This must run inside the same transaction as a session-bound HTTP write so
/// logout, device revocation, and account deletion are ordered with the write.
pub(crate) async fn require_active_session_device_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user: &auth::AuthUser,
) -> Result<(), ApiError> {
    let session = sqlx::query_as::<_, (Option<String>, String)>(
        "UPDATE sessions SET revoked_at=revoked_at WHERE session_id=? AND user_id=? AND device_id=? AND access_hash=? RETURNING revoked_at,access_expires_at",
    )
    .bind(&user.session_id)
    .bind(&user.user_id)
    .bind(&user.device_id)
    .bind(&user.access_hash)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let Some((revoked_at, access_expires_at)) = session else {
        return Err(ApiError::unauthorized());
    };
    if revoked_at.is_some()
        || chrono::DateTime::parse_from_rfc3339(&access_expires_at)
            .map_or(true, |expires| expires <= chrono::Utc::now())
    {
        return Err(ApiError::unauthorized());
    }

    require_active_account_tx(tx, &user.user_id).await?;
    let device_status: Option<String> =
        sqlx::query_scalar("SELECT status FROM devices WHERE device_id=? AND user_id=?")
            .bind(&user.device_id)
            .bind(&user.user_id)
            .fetch_optional(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    if device_status.as_deref() != Some("active") {
        return Err(ApiError::forbidden(
            "DEVICE_REVOKED",
            "device is not active",
        ));
    }

    // Recheck the independent redaction marker after taking SQLite's writer
    // reservation. Authentication may have read "no report" before a
    // concurrent first publication; every session-bound write fence must
    // therefore invalidate again in this transaction.
    if !user.declares_sync_redaction_v1 {
        sqlx::query(
            "UPDATE device_redaction_capability_reports SET invalidated_at=? \
             WHERE device_id=? AND user_id=? AND invalidated_at IS NULL",
        )
        .bind(now_rfc3339())
        .bind(&user.device_id)
        .bind(&user.user_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    }
    Ok(())
}

/// Rechecks an already-authenticated collaboration socket using its immutable
/// login-session identity instead of its rotating access-token hash. Refresh
/// may replace the hash while preserving the same session; the socket remains
/// valid only while that exact session/device/account stays active and its
/// refresh lifetime has not elapsed. The no-op UPDATE acquires SQLite's writer
/// lock so revocation and account/device lifecycle changes are ordered with
/// the connection check.
pub(crate) async fn require_active_collaboration_session_tx(
    tx: &mut Transaction<'_, Sqlite>,
    session_id: &str,
    user_id: &str,
    device_id: &str,
) -> Result<(), ApiError> {
    let session = sqlx::query_as::<_, (Option<String>, String)>(
        "UPDATE sessions SET revoked_at=revoked_at WHERE session_id=? AND user_id=? AND device_id=? RETURNING revoked_at,refresh_expires_at",
    )
    .bind(session_id)
    .bind(user_id)
    .bind(device_id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let Some((revoked_at, refresh_expires_at)) = session else {
        return Err(ApiError::unauthorized());
    };
    if revoked_at.is_some()
        || chrono::DateTime::parse_from_rfc3339(&refresh_expires_at)
            .map_or(true, |expires| expires <= chrono::Utc::now())
    {
        return Err(ApiError::unauthorized());
    }

    require_active_account_tx(tx, user_id).await?;
    let device_status: Option<String> =
        sqlx::query_scalar("SELECT status FROM devices WHERE device_id=? AND user_id=?")
            .bind(device_id)
            .bind(user_id)
            .fetch_optional(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    if device_status.as_deref() != Some("active") {
        return Err(ApiError::forbidden(
            "DEVICE_REVOKED",
            "device is not active",
        ));
    }
    Ok(())
}

/// Rechecks a bearer principal inside the same read transaction as protected
/// data. Unlike `require_active_session_device_tx`, this helper does not
/// acquire SQLite's writer lock. Call it before any other query in a
/// read-only transaction so the session check and following data queries use
/// one SQLite snapshot.
pub(crate) async fn require_active_session_device_read_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user: &auth::AuthUser,
) -> Result<(), ApiError> {
    let session = sqlx::query_as::<_, (Option<String>, String, String, String)>(
        "SELECT s.revoked_at,s.access_expires_at,u.status,d.status FROM sessions s JOIN users u ON u.user_id=s.user_id JOIN devices d ON d.device_id=s.device_id WHERE s.session_id=? AND s.user_id=? AND s.device_id=? AND s.access_hash=?",
    )
    .bind(&user.session_id)
    .bind(&user.user_id)
    .bind(&user.device_id)
    .bind(&user.access_hash)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let Some((revoked_at, access_expires_at, account_status, device_status)) = session else {
        return Err(ApiError::unauthorized());
    };
    if revoked_at.is_some()
        || chrono::DateTime::parse_from_rfc3339(&access_expires_at)
            .map_or(true, |expires| expires <= chrono::Utc::now())
        || account_status != "active"
    {
        return Err(ApiError::unauthorized());
    }
    if device_status != "active" {
        return Err(ApiError::forbidden(
            "DEVICE_REVOKED",
            "device is not active",
        ));
    }
    Ok(())
}

/// Session-bound counterpart to `require_vault_write_tx`. The user-ID helper
/// remains available to internal maintenance and tests that have no HTTP
/// bearer session.
pub(crate) async fn require_authenticated_vault_write_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user: &auth::AuthUser,
    vault_id: &str,
) -> Result<(String, i64, i64), ApiError> {
    require_active_session_device_tx(tx, user).await?;
    let access = require_vault_write_tx(tx, &user.user_id, vault_id).await?;
    require_redaction_client_for_vault_tx(tx, vault_id, user.declares_sync_redaction_v1).await?;
    Ok(access)
}

/// Fails closed for pre-redaction clients once a Vault has a durable
/// redaction statement. Callers must invoke this only after authenticating the
/// session and checking Vault membership, in the same transaction as the
/// payload read or write.
pub(crate) async fn require_redaction_client_for_vault_tx(
    tx: &mut Transaction<'_, Sqlite>,
    vault_id: &str,
    declares_sync_redaction_v1: bool,
) -> Result<(), ApiError> {
    let has_redactions: bool =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM record_redactions WHERE vault_id=?)")
            .bind(vault_id)
            .fetch_one(&mut **tx)
            .await
            .map_err(ApiError::internal)?;
    if has_redactions && !declares_sync_redaction_v1 {
        return Err(ApiError::new(
            axum::http::StatusCode::UPGRADE_REQUIRED,
            "CLIENT_REDACTION_CAPABILITY_REQUIRED",
            "this Vault contains redacted records and requires a compatible client",
        ));
    }
    Ok(())
}

/// Rechecks membership and deletion state after the caller has begun its
/// mutation transaction. The no-op update acquires SQLite's writer lock so a
/// concurrent delete, cancel, or purge is ordered before or after this write.
pub(crate) async fn require_vault_write_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: &str,
    vault_id: &str,
) -> Result<(String, i64, i64), ApiError> {
    let locked = sqlx::query("UPDATE vaults SET state=state WHERE vault_id=?")
        .bind(vault_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    if locked.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    require_active_account_tx(tx, user_id).await?;
    let row = sqlx::query_as::<_, (String, i64, i64, String)>(
        "SELECT CASE WHEN vm.role='editor' AND EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='viewer') THEN 'viewer' ELSE vm.role END AS role,v.active_epoch,v.membership_version,v.state FROM vaults v JOIN vault_members vm ON vm.vault_id=v.vault_id WHERE v.vault_id=? AND vm.user_id=? AND vm.state='active' AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='none')",
    )
    .bind(vault_id)
    .bind(user_id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    let Some((role, epoch, membership_version, status)) = row else {
        return Err(ApiError::not_found());
    };
    if status == "deleting" {
        return Err(ApiError::vault_deletion_pending());
    }
    if role == "viewer" {
        return Err(ApiError::forbidden("VAULT_READ_ONLY", "vault is read-only"));
    }
    Ok((role, epoch, membership_version))
}

/// Rechecks active membership while serializing an export/read transaction
/// against the final purge. Deleting vaults remain readable until purge wins
/// the SQLite writer lock; this helper intentionally imposes no role check.
pub(crate) async fn require_vault_read_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: &str,
    vault_id: &str,
) -> Result<(String, i64, i64, String), ApiError> {
    let locked = sqlx::query("UPDATE vaults SET state=state WHERE vault_id=?")
        .bind(vault_id)
        .execute(&mut **tx)
        .await
        .map_err(ApiError::internal)?;
    if locked.rows_affected() == 0 {
        return Err(ApiError::not_found());
    }
    require_active_account_tx(tx, user_id).await?;
    let row = sqlx::query_as::<_, (String, i64, i64, String)>(
        "SELECT CASE WHEN vm.role='editor' AND EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='viewer') THEN 'viewer' ELSE vm.role END AS role,v.active_epoch,v.membership_version,v.state FROM vaults v JOIN vault_members vm ON vm.vault_id=v.vault_id WHERE v.vault_id=? AND vm.user_id=? AND vm.state='active' AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='none')",
    )
    .bind(vault_id)
    .bind(user_id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    row.ok_or_else(ApiError::not_found)
}

/// Checks Vault read access without upgrading a read transaction to a writer.
/// Use for read-only endpoints that bind this authorization check and data
/// retrieval to one SQLite snapshot rather than serializing with all writers.
pub(crate) async fn require_vault_read_snapshot_tx(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: &str,
    vault_id: &str,
) -> Result<(), ApiError> {
    let member: Option<i64> = sqlx::query_scalar(
        "SELECT 1 FROM vaults v JOIN vault_members vm ON vm.vault_id=v.vault_id JOIN users u ON u.user_id=vm.user_id WHERE v.vault_id=? AND vm.user_id=? AND vm.state='active' AND NOT EXISTS(SELECT 1 FROM cloud_member_restrictions cr WHERE cr.vault_id=vm.vault_id AND cr.user_id=vm.user_id AND cr.max_role='none') AND u.status='active'",
    )
    .bind(vault_id)
    .bind(user_id)
    .fetch_optional(&mut **tx)
    .await
    .map_err(ApiError::internal)?;
    if member.is_some() {
        Ok(())
    } else {
        Err(ApiError::not_found())
    }
}

pub(crate) async fn ensure_active_device(
    state: &AppState,
    user_id: &str,
    device_id: &str,
) -> Result<String, ApiError> {
    let status: Option<String> =
        sqlx::query_scalar("SELECT status FROM devices WHERE device_id=? AND user_id=?")
            .bind(device_id)
            .bind(user_id)
            .fetch_optional(&state.db)
            .await
            .map_err(ApiError::internal)?;
    match status.as_deref() {
        Some("active") => Ok(device_id.to_owned()),
        _ => Err(ApiError::forbidden(
            "DEVICE_REVOKED",
            "device is not active",
        )),
    }
}
