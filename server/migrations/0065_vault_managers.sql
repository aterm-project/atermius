-- Vault managers. The column follows the signed membership manifest; it is not
-- a role: a manager stays an `editor` everywhere.
ALTER TABLE vault_members ADD COLUMN manager INTEGER NOT NULL DEFAULT 0 CHECK (manager IN (0,1));

-- A device's signed statement that it verifies manager-signed membership.
CREATE TABLE IF NOT EXISTS device_membership_roles (
    device_id TEXT PRIMARY KEY REFERENCES devices(device_id) ON DELETE CASCADE,
    user_id TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    report_json TEXT NOT NULL,
    signature TEXT NOT NULL,
    reported_at TEXT NOT NULL
);

-- Key envelopes outlive the device that signed them (vault_device_archives
-- keeps its public key). With the former cascade, purging the account of a
-- manager or former owner deleted other members' current keys.
CREATE TABLE vault_key_envelopes_next (
    vault_id TEXT NOT NULL REFERENCES vaults(vault_id) ON DELETE CASCADE,
    epoch INTEGER NOT NULL,
    recipient_user_id TEXT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    recipient_device_id TEXT NOT NULL REFERENCES devices(device_id) ON DELETE CASCADE,
    envelope TEXT NOT NULL,
    envelope_signature TEXT NOT NULL,
    signer_device_id TEXT NOT NULL,
    membership_version INTEGER NOT NULL,
    PRIMARY KEY(vault_id, epoch, recipient_device_id)
);
INSERT INTO vault_key_envelopes_next(vault_id,epoch,recipient_user_id,recipient_device_id,envelope,envelope_signature,signer_device_id,membership_version)
    SELECT vault_id,epoch,recipient_user_id,recipient_device_id,envelope,envelope_signature,signer_device_id,membership_version FROM vault_key_envelopes;
DROP TABLE vault_key_envelopes;
ALTER TABLE vault_key_envelopes_next RENAME TO vault_key_envelopes;
CREATE INDEX IF NOT EXISTS idx_vault_key_envelopes_recipient_user
    ON vault_key_envelopes(recipient_user_id, vault_id, epoch);
