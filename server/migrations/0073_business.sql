-- Business amounts are integer CNY fen. Active subscriptions and balances
-- are projections of paid orders and immutable ledger entries.
CREATE TABLE biz_sessions (
 token_hash TEXT PRIMARY KEY, session_id TEXT NOT NULL UNIQUE REFERENCES sessions(session_id) ON DELETE CASCADE,
 expires INTEGER NOT NULL
);
CREATE TABLE biz_settings (
 id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL DEFAULT 1,
 aff_bps INTEGER NOT NULL DEFAULT 0 CHECK(aff_bps BETWEEN 0 AND 10000),
 ad_bps INTEGER NOT NULL DEFAULT 0 CHECK(ad_bps BETWEEN 0 AND 10000),
 signup INTEGER NOT NULL DEFAULT 0 CHECK(signup>=0),
 minimum INTEGER NOT NULL DEFAULT 10000 CHECK(minimum>0),
 hold_days INTEGER NOT NULL DEFAULT 7 CHECK(hold_days BETWEEN 0 AND 365),
 channel TEXT NOT NULL DEFAULT '', instructions TEXT NOT NULL DEFAULT '',
 transfer_enabled INTEGER NOT NULL DEFAULT 0, withdrawal_enabled INTEGER NOT NULL DEFAULT 0
);
INSERT INTO biz_settings(id) VALUES(1);
CREATE TABLE biz_groups (id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, discount INTEGER NOT NULL CHECK(discount BETWEEN 0 AND 9900));
CREATE TABLE biz_profiles (user_id TEXT PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE,
 group_id TEXT REFERENCES biz_groups(id), memo TEXT NOT NULL DEFAULT '');
CREATE TABLE biz_plans (id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE, description TEXT NOT NULL,
 price INTEGER NOT NULL CHECK(price>0), days INTEGER NOT NULL CHECK(days>0),
 vaults INTEGER NOT NULL CHECK(vaults>0), active INTEGER NOT NULL, created INTEGER NOT NULL);
CREATE TABLE biz_codes (id TEXT PRIMARY KEY, kind TEXT NOT NULL CHECK(kind IN ('coupon','gift')),
 digest TEXT NOT NULL UNIQUE, label TEXT NOT NULL, value INTEGER NOT NULL CHECK(value>0), remaining INTEGER NOT NULL CHECK(remaining>=0),
 expires INTEGER NOT NULL, active INTEGER NOT NULL, created INTEGER NOT NULL);
CREATE TABLE biz_orders (
 id TEXT PRIMARY KEY, user_id TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('plan','recharge','grant')),
 plan TEXT, title TEXT NOT NULL, price INTEGER NOT NULL, amount INTEGER NOT NULL CHECK(amount>=0),
 days INTEGER NOT NULL, vaults INTEGER NOT NULL, code_id TEXT REFERENCES biz_codes(id),
 state TEXT NOT NULL CHECK(state IN ('pending','submitted','paid','cancelled','refunded')),
 channel TEXT NOT NULL DEFAULT '', ref TEXT NOT NULL DEFAULT '', note TEXT NOT NULL DEFAULT '',
 created INTEGER NOT NULL, paid INTEGER, starts INTEGER, ends INTEGER, refunded INTEGER,
 fee_bps INTEGER NOT NULL DEFAULT 0, affiliate TEXT, source TEXT, hold_days INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX biz_orders_user ON biz_orders(user_id,state,ends);
CREATE INDEX biz_orders_created ON biz_orders(created DESC);
CREATE UNIQUE INDEX biz_receipt ON biz_orders(channel,ref) WHERE channel='manual' AND state IN ('paid','refunded');
CREATE UNIQUE INDEX biz_coupon_user ON biz_orders(user_id,code_id) WHERE code_id IS NOT NULL AND state!='cancelled';
CREATE TABLE biz_ledger (id INTEGER PRIMARY KEY, user_id TEXT NOT NULL, pocket TEXT NOT NULL CHECK(pocket IN ('balance','earnings')),
 amount INTEGER NOT NULL CHECK(amount!=0), kind TEXT NOT NULL, ref TEXT NOT NULL, memo TEXT NOT NULL, created INTEGER NOT NULL,
 UNIQUE(user_id,pocket,kind,ref));
CREATE INDEX biz_ledger_user ON biz_ledger(user_id,pocket);
CREATE TABLE biz_payouts(id TEXT PRIMARY KEY, user_id TEXT NOT NULL, amount INTEGER NOT NULL CHECK(amount>0),
 destination TEXT NOT NULL, state TEXT NOT NULL CHECK(state IN ('pending','sent','rejected')), note TEXT NOT NULL DEFAULT '', created INTEGER NOT NULL);
CREATE TABLE biz_advertisers (user_id TEXT PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE,
 name TEXT NOT NULL, contact TEXT NOT NULL, description TEXT NOT NULL,
 state TEXT NOT NULL CHECK(state IN ('pending','approved','rejected','suspended')), note TEXT NOT NULL, created INTEGER NOT NULL);
CREATE TABLE biz_links (id TEXT PRIMARY KEY, owner TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
 kind TEXT NOT NULL CHECK(kind IN ('aff','ad','source')), title TEXT NOT NULL, channel TEXT NOT NULL, active INTEGER NOT NULL,
 clicks INTEGER NOT NULL DEFAULT 0, created INTEGER NOT NULL);
CREATE INDEX biz_links_owner ON biz_links(owner);
CREATE TABLE biz_referrals (user_id TEXT PRIMARY KEY REFERENCES users(user_id) ON DELETE CASCADE, owner TEXT NOT NULL,
 kind TEXT NOT NULL, link_id TEXT, created INTEGER NOT NULL, CHECK(user_id!=owner));
CREATE INDEX biz_referrals_owner ON biz_referrals(owner);
CREATE TABLE biz_rewards (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, source TEXT NOT NULL,
 kind TEXT NOT NULL, ref TEXT NOT NULL, amount INTEGER NOT NULL CHECK(amount>0), release_at INTEGER NOT NULL,
 state TEXT NOT NULL CHECK(state IN ('pending','released','reversed','rejected')), created INTEGER NOT NULL,
 UNIQUE(kind,ref));
CREATE INDEX biz_rewards_user ON biz_rewards(user_id,state);
CREATE TABLE biz_posts(id TEXT PRIMARY KEY, kind TEXT NOT NULL CHECK(kind IN ('notice','material','help','ad')),
 title TEXT NOT NULL, body TEXT NOT NULL, url TEXT NOT NULL, active INTEGER NOT NULL, created INTEGER NOT NULL);
CREATE TABLE biz_tickets (id TEXT PRIMARY KEY, user_id TEXT NOT NULL, title TEXT NOT NULL, state TEXT NOT NULL,
 created INTEGER NOT NULL, updated INTEGER NOT NULL);
CREATE INDEX biz_tickets_user ON biz_tickets(user_id);
CREATE TABLE biz_messages (id INTEGER PRIMARY KEY, ticket TEXT NOT NULL REFERENCES biz_tickets(id), staff INTEGER NOT NULL, body TEXT NOT NULL, created INTEGER NOT NULL);
CREATE INDEX biz_messages_thread ON biz_messages(ticket,id);
CREATE TABLE biz_operations (id TEXT PRIMARY KEY, actor TEXT NOT NULL, action TEXT NOT NULL, target TEXT NOT NULL, created INTEGER NOT NULL);
CREATE INDEX biz_operations_date ON biz_operations(created DESC);
CREATE INDEX biz_operations_actor ON biz_operations(actor,created);
CREATE INDEX biz_referrals_link ON biz_referrals(link_id);
-- An account id is chosen by the enrolling client. Never let a newly created
-- account inherit retained finance records belonging to a deleted account.
CREATE TRIGGER biz_retire_user BEFORE DELETE ON users
BEGIN
    UPDATE biz_orders SET user_id='retired-'||OLD.user_id WHERE user_id=OLD.user_id;
    UPDATE biz_orders SET affiliate=NULL,fee_bps=0 WHERE affiliate=OLD.user_id;
    UPDATE biz_ledger SET user_id='retired-'||OLD.user_id WHERE user_id=OLD.user_id;
    UPDATE biz_payouts SET user_id='retired-'||OLD.user_id,destination='' WHERE user_id=OLD.user_id;
    UPDATE biz_operations SET actor='retired-'||OLD.user_id WHERE actor=OLD.user_id;
    UPDATE biz_rewards SET user_id='retired-'||OLD.user_id WHERE user_id=OLD.user_id;
    DELETE FROM biz_referrals WHERE owner=OLD.user_id;
    DELETE FROM biz_tickets WHERE user_id=OLD.user_id;
END;
