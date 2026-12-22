-- Instance roles granted in the admin console. The root administrators stay in
-- ATERMIUS_ADMIN_USERNAMES and never have a row that matters here.
CREATE TABLE instance_roles (
    user_id TEXT PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE,
    role TEXT NOT NULL CHECK (role IN ('admin', 'auditor')),
    granted_by TEXT REFERENCES users(user_id) ON DELETE SET NULL,
    granted_at TEXT NOT NULL
);

-- Entering the password again has its own limit, apart from signing in.
DROP TRIGGER IF EXISTS auth_rate_limits_count_insert;
DROP TRIGGER IF EXISTS auth_rate_limits_count_delete;
DROP INDEX IF EXISTS idx_auth_rate_limits_expiry;
ALTER TABLE auth_rate_limits RENAME TO auth_rate_limits_old;
CREATE TABLE auth_rate_limits (
    scope TEXT NOT NULL CHECK (scope IN ('user', 'pair', 'ip')),
    endpoint TEXT NOT NULL CHECK (endpoint IN (
        'prelogin', 'login', 'mfa_login', 'register', 'recovery_start', 'recovery_complete',
        'cli_device_start', 'cli_device_review', 'step_up'
    )),
    subject_hash TEXT NOT NULL,
    window_started INTEGER NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    PRIMARY KEY(scope, endpoint, subject_hash, window_started)
);
INSERT INTO auth_rate_limits(scope, endpoint, subject_hash, window_started, attempts)
SELECT scope, endpoint, subject_hash, window_started, attempts FROM auth_rate_limits_old;
DROP TABLE auth_rate_limits_old;
CREATE INDEX idx_auth_rate_limits_expiry ON auth_rate_limits(window_started);
CREATE TRIGGER auth_rate_limits_count_insert
AFTER INSERT ON auth_rate_limits
BEGIN
    UPDATE auth_rate_limit_meta SET bucket_count=bucket_count+1 WHERE id=1;
END;
CREATE TRIGGER auth_rate_limits_count_delete
AFTER DELETE ON auth_rate_limits
BEGIN
    UPDATE auth_rate_limit_meta SET bucket_count=bucket_count-1 WHERE id=1;
END;
