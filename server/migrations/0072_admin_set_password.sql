-- A password chosen by an administrator is never device-enrollment authority.
-- A later personal password change or recovery advances credential_version.
ALTER TABLE auth_credentials ADD COLUMN admin_set_version INTEGER;
