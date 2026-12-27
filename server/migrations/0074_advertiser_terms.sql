ALTER TABLE biz_advertisers ADD COLUMN terms TEXT CHECK(terms IS NULL OR json_valid(terms));
ALTER TABLE biz_orders ADD COLUMN repeat_bps INTEGER;
ALTER TABLE biz_orders ADD COLUMN commission_until INTEGER;
ALTER TABLE biz_links ADD COLUMN landing TEXT NOT NULL DEFAULT '/' CHECK(landing IN ('/','/user','/user/store','/user/content'));
CREATE INDEX biz_ad_budget ON biz_rewards(user_id,kind,created);

-- Legacy card creation events did not contain the actual row ID.
UPDATE biz_operations SET target='' WHERE action='code';
