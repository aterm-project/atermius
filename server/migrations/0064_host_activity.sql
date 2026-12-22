-- Who is using a Host: short-lived, session-scoped leases. Like presence they
-- are operational state, never record history or audit, and carry only a Host
-- record id, how it is reached and when the connection started. A client_id is
-- one window of the app: several share a login session and report separately.
CREATE TABLE IF NOT EXISTS host_activity (
    vault_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    session_id TEXT NOT NULL,
    client_id TEXT NOT NULL,
    connection_id TEXT NOT NULL,
    host_id TEXT NOT NULL,
    via TEXT NOT NULL CHECK (via IN ('direct', 'server', 'device')),
    started_at TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    PRIMARY KEY (vault_id, session_id, client_id, connection_id),
    FOREIGN KEY (vault_id, user_id)
        REFERENCES vault_members(vault_id, user_id) ON DELETE CASCADE,
    FOREIGN KEY (device_id) REFERENCES devices(device_id) ON DELETE CASCADE,
    FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_host_activity_expiry ON host_activity(expires_at);
CREATE INDEX IF NOT EXISTS idx_host_activity_vault_user
    ON host_activity(vault_id, user_id, expires_at);
CREATE INDEX IF NOT EXISTS idx_host_activity_session ON host_activity(session_id);
-- One report per session and Vault every second.
CREATE TABLE IF NOT EXISTS host_activity_limits (
    vault_id TEXT NOT NULL,
    session_id TEXT NOT NULL,
    last_put_at INTEGER NOT NULL, -- Unix milliseconds.
    PRIMARY KEY (vault_id, session_id),
    FOREIGN KEY (vault_id) REFERENCES vaults(vault_id) ON DELETE CASCADE,
    FOREIGN KEY (session_id) REFERENCES sessions(session_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_host_activity_limit_age ON host_activity_limits(last_put_at);
-- A reminder, not a lock. The note is sealed with the Vault key by the client.
CREATE TABLE IF NOT EXISTS host_maintenance (
    vault_id TEXT NOT NULL,
    host_id TEXT NOT NULL,
    set_by_user_id TEXT NOT NULL,
    set_at TEXT NOT NULL,
    until_epoch INTEGER NOT NULL,
    note_envelope TEXT,
    PRIMARY KEY (vault_id, host_id),
    FOREIGN KEY (vault_id) REFERENCES vaults(vault_id) ON DELETE CASCADE,
    FOREIGN KEY (set_by_user_id) REFERENCES users(user_id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_host_maintenance_expiry ON host_maintenance(until_epoch);
