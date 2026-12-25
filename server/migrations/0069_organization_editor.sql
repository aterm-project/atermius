-- Preserve legacy 'member' storage and the existing composite foreign keys.
-- Upgrades do not grant any existing account access to additional Vaults.
ALTER TABLE cloud_org_members ADD COLUMN is_editor INTEGER NOT NULL DEFAULT 0
    CHECK (is_editor IN (0,1) AND (is_editor=0 OR role='member'));
ALTER TABLE cloud_org_invitations ADD COLUMN is_editor INTEGER NOT NULL DEFAULT 0
    CHECK (is_editor IN (0,1) AND (is_editor=0 OR role='member'));
