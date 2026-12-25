-- Finds the caller's newest snapshot of a Vault at one watermark, so that an
-- unchanged Vault is not copied again for every request.
CREATE INDEX IF NOT EXISTS idx_snapshots_requester_watermark
    ON snapshots(vault_id, requested_by, high_watermark, expires_at);
