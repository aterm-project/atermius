-- One short-lived authorization per account. The clear code is never stored.
CREATE TABLE admin_password_resets (
    user_id TEXT PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE,
    code_hash TEXT NOT NULL UNIQUE,
    issued_by TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    generation TEXT NOT NULL,
    credential_version INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    CHECK (issued_by <> user_id)
);
CREATE INDEX admin_password_resets_issuer ON admin_password_resets(issued_by);

CREATE TRIGGER invalidate_password_resets_on_deactivation
AFTER UPDATE OF status ON users
WHEN OLD.status = 'active' AND NEW.status <> 'active'
BEGIN
    DELETE FROM admin_password_resets WHERE user_id = NEW.user_id OR issued_by = NEW.user_id;
END;
