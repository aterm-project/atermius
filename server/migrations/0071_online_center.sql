-- Independent of administrator-issued invitations, Vault grants and organization membership.
CREATE TABLE online_settings (
    id INTEGER PRIMARY KEY CHECK(id = 1),
    revision INTEGER NOT NULL DEFAULT 1,
    member_daily INTEGER NOT NULL DEFAULT 0 CHECK(member_daily BETWEEN 0 AND 100),
    instance_daily INTEGER NOT NULL DEFAULT 50 CHECK(instance_daily BETWEEN 1 AND 10000),
    lifetime_days INTEGER NOT NULL DEFAULT 7 CHECK(lifetime_days BETWEEN 1 AND 30),
    notice TEXT NOT NULL DEFAULT ''
);
INSERT INTO online_settings(id) VALUES(1);

CREATE TABLE online_invitations (
    id TEXT PRIMARY KEY,
    token_hash TEXT NOT NULL UNIQUE,
    issuer TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    created INTEGER NOT NULL,
    expires INTEGER NOT NULL CHECK(expires > created),
    redeemed INTEGER,
    recipient TEXT REFERENCES users(user_id) ON DELETE SET NULL,
    revoked INTEGER,
    CHECK(redeemed IS NULL OR revoked IS NULL)
);
CREATE INDEX online_by_member ON online_invitations(issuer,created DESC,id DESC);
CREATE INDEX online_by_date ON online_invitations(created DESC,id DESC);
CREATE INDEX online_by_recipient ON online_invitations(recipient);
CREATE INDEX online_retention ON online_invitations(COALESCE(redeemed,revoked,expires));
CREATE TRIGGER online_revoke_on_disable AFTER UPDATE OF status ON users
WHEN NEW.status <> 'active' AND OLD.status = 'active'
BEGIN
    UPDATE online_invitations SET revoked=unixepoch()
      WHERE issuer=NEW.user_id AND redeemed IS NULL AND revoked IS NULL AND expires>unixepoch();
END;
