-- Offer IDs and order references stay stable across the Pro -> Basic and
-- Team -> Pro rename. An entitlement is a payment-time snapshot, not a join
-- to the mutable price list. Only the hosted opt-in enforces these limits.
ALTER TABLE biz_plans ADD COLUMN tier INTEGER NOT NULL DEFAULT 0 CHECK(tier BETWEEN 0 AND 3);
ALTER TABLE biz_plans ADD COLUMN extra_nodes INTEGER NOT NULL DEFAULT 0 CHECK(extra_nodes BETWEEN 0 AND 200);
ALTER TABLE biz_orders ADD COLUMN tier INTEGER NOT NULL DEFAULT 0 CHECK(tier BETWEEN 0 AND 3);
ALTER TABLE biz_orders ADD COLUMN extra_nodes INTEGER NOT NULL DEFAULT 0 CHECK(extra_nodes BETWEEN 0 AND 200);
ALTER TABLE biz_settings ADD COLUMN node_catalog INTEGER NOT NULL DEFAULT 0;

CREATE TABLE biz_seats (
    member TEXT PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE,
    sponsor TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    created INTEGER NOT NULL, accepted INTEGER,
    CHECK(member<>sponsor)
);
CREATE INDEX biz_seats_sponsor ON biz_seats(sponsor);
CREATE TABLE biz_nodes (
    device_id TEXT PRIMARY KEY REFERENCES devices(device_id) ON DELETE CASCADE,
    owner TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    paused INTEGER NOT NULL DEFAULT 0 CHECK(paused IN (0,1)),
    registered INTEGER NOT NULL
);
CREATE INDEX biz_nodes_owner ON biz_nodes(owner);
-- Require a real CLI enrollment. Neither a client-supplied name nor the
-- advertised platform is sufficient to classify a device as headless.
INSERT INTO biz_nodes(device_id,owner,registered)
 SELECT r.device_id,r.user_id,unixepoch() FROM remote_access_devices r
 JOIN cli_device_logins l ON l.cli_device_id=r.device_id AND l.user_id=r.user_id
 WHERE r.remote_access_enabled=1 AND l.token_hash IS NOT NULL AND l.expires_at>unixepoch();

CREATE VIEW biz_current_orders AS
 SELECT * FROM biz_orders WHERE state='paid' AND starts<=unixepoch() AND ends>unixepoch();
CREATE VIEW biz_own_access AS
 SELECT user_id,MAX(tier) AS tier,MAX(vaults) AS vaults,MAX(connections) AS connections,
        SUM(extra_nodes) AS packs FROM biz_current_orders GROUP BY user_id;
CREATE VIEW biz_access AS
 SELECT u.user_id, COALESCE(b.tier,a.tier,0) AS tier,
        COALESCE(b.user_id,u.user_id) AS payer,
        MAX(COALESCE(a.vaults,0),COALESCE(b.vaults,0)) AS vaults,
        MAX(COALESCE(a.connections,0),COALESCE(b.connections,0)) AS connections,
        CASE COALESCE(b.tier,a.tier,0) WHEN 1 THEN 1 WHEN 2 THEN 5 WHEN 3 THEN 20 ELSE 0 END
        + CASE WHEN COALESCE(b.tier,a.tier,0)>0 THEN COALESCE(b.packs,a.packs,0) ELSE 0 END AS slots
 FROM users u LEFT JOIN biz_own_access a ON a.user_id=u.user_id
 LEFT JOIN biz_seats s ON s.member=u.user_id AND s.accepted IS NOT NULL AND COALESCE(a.tier,0)<3
 LEFT JOIN biz_own_access b ON b.user_id=s.sponsor AND b.tier=3
   AND EXISTS(SELECT 1 FROM users x WHERE x.user_id=b.user_id AND x.status='active')
 WHERE u.status='active';
CREATE VIEW biz_node_usage AS
 SELECT n.device_id,n.owner,a.payer,a.slots,
        ROW_NUMBER() OVER(PARTITION BY a.payer ORDER BY n.registered,n.device_id) AS position
 FROM biz_nodes n JOIN biz_access a ON a.user_id=n.owner
 JOIN devices d ON d.device_id=n.device_id AND d.user_id=n.owner AND d.status='active'
 WHERE n.paused=0 AND EXISTS(SELECT 1 FROM cli_device_logins l JOIN sessions s ON s.session_id=l.login_id
     WHERE l.cli_device_id=n.device_id AND l.user_id=n.owner AND l.expires_at>unixepoch()
       AND s.revoked_at IS NULL AND s.refresh_expires_at>strftime('%Y-%m-%dT%H:%M:%f+00:00','now')
       AND s.access_hash=l.token_hash);
CREATE TABLE biz_resources (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK(kind IN ('jump','vm','mcp','automation')),
    name TEXT NOT NULL, region TEXT NOT NULL, note TEXT NOT NULL,
    endpoint TEXT NOT NULL DEFAULT '', state TEXT NOT NULL CHECK(state IN ('requested','active','rejected','closed')),
    created INTEGER NOT NULL, updated INTEGER NOT NULL
);
CREATE INDEX biz_resources_owner ON biz_resources(user_id,kind,state);
-- A node owner may separately publish an SSH endpoint for the current
-- billing team. Neither the CLI capability nor private keys are shared.
ALTER TABLE biz_nodes ADD COLUMN shared_with TEXT REFERENCES users(user_id) ON DELETE SET NULL;
ALTER TABLE biz_nodes ADD COLUMN endpoint TEXT;

CREATE TABLE biz_agent_tokens (
 id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
 label TEXT NOT NULL, digest TEXT NOT NULL UNIQUE, created INTEGER NOT NULL, expires INTEGER NOT NULL, last_used INTEGER,
 team TEXT REFERENCES users(user_id) ON DELETE CASCADE, approved INTEGER
);
CREATE INDEX biz_tokens_owner ON biz_agent_tokens(owner);
CREATE TABLE biz_checks (
 id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
 device_id TEXT NOT NULL REFERENCES devices(device_id) ON DELETE CASCADE,
 minutes INTEGER NOT NULL CHECK(minutes BETWEEN 5 AND 1440), next_at INTEGER NOT NULL,
 last_run INTEGER, last_state TEXT NOT NULL DEFAULT 'pending', failures INTEGER NOT NULL DEFAULT 0,
 UNIQUE(owner,device_id)
);
CREATE INDEX biz_next_monitor ON biz_checks(next_at);
CREATE TABLE biz_agent_events (
 id INTEGER PRIMARY KEY,owner TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
 agent TEXT NOT NULL, action TEXT NOT NULL, result TEXT NOT NULL, created INTEGER NOT NULL
);
CREATE INDEX biz_events_owner ON biz_agent_events(owner,id DESC);

CREATE TRIGGER biz_release_team_access AFTER DELETE ON biz_seats
BEGIN
 DELETE FROM biz_agent_tokens WHERE owner=OLD.member AND team=OLD.sponsor;
 UPDATE biz_nodes SET shared_with=NULL,endpoint=NULL WHERE owner=OLD.member AND shared_with=OLD.sponsor;
END;
