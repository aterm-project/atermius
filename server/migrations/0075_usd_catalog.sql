-- Never relabel existing CNY amounts. A populated legacy installation must
-- reconcile them before this upgrade. The migration is atomic.
CREATE TABLE biz_usd_preflight (
    clear INTEGER NOT NULL CONSTRAINT reconcile_legacy_cny_before_usd CHECK(clear=1)
);
INSERT INTO biz_usd_preflight VALUES (
    NOT EXISTS (SELECT 1 FROM biz_orders)
    AND NOT EXISTS (SELECT 1 FROM biz_ledger)
    AND NOT EXISTS (SELECT 1 FROM biz_plans)
    AND NOT EXISTS (SELECT 1 FROM biz_codes)
    AND NOT EXISTS (SELECT 1 FROM biz_rewards)
    AND NOT EXISTS (SELECT 1 FROM biz_payouts)
    AND NOT EXISTS (SELECT 1 FROM biz_advertisers WHERE terms IS NOT NULL)
    AND NOT EXISTS (SELECT 1 FROM biz_settings WHERE signup!=0 OR minimum!=10000
        OR withdrawal_enabled=1 OR channel!='' OR instructions!='')
);
DROP TABLE biz_usd_preflight;

-- All monetary fields use integer US cents. Rates remain basis points.
ALTER TABLE biz_settings ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency='USD');
ALTER TABLE biz_settings ADD COLUMN catalog TEXT NOT NULL DEFAULT '';
ALTER TABLE biz_settings ADD COLUMN base_connections INTEGER NOT NULL DEFAULT 0 CHECK(base_connections BETWEEN 0 AND 256);
ALTER TABLE biz_plans ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency='USD');
ALTER TABLE biz_plans ADD COLUMN connections INTEGER NOT NULL DEFAULT 0 CHECK(connections BETWEEN 0 AND 256);
ALTER TABLE biz_plans ADD COLUMN family TEXT;
ALTER TABLE biz_orders ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency='USD');
ALTER TABLE biz_orders ADD COLUMN connections INTEGER NOT NULL DEFAULT 0 CHECK(connections BETWEEN 0 AND 256);
ALTER TABLE biz_orders ADD COLUMN family TEXT;
ALTER TABLE biz_ledger ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency='USD');
ALTER TABLE biz_rewards ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency='USD');
ALTER TABLE biz_payouts ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency='USD');
ALTER TABLE biz_codes ADD COLUMN currency TEXT NOT NULL DEFAULT 'USD' CHECK(currency='USD');
CREATE INDEX biz_order_family ON biz_orders(user_id, family, state, ends);
