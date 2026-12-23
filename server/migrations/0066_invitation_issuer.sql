-- Who issued an account invitation. NULL for the operator CLI, for older rows
-- and once the issuer's account is purged.
ALTER TABLE account_invitations ADD COLUMN created_by TEXT;
