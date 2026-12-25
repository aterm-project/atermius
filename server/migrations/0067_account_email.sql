-- An account has a username and, optionally, an email. Either one signs in, so
-- one name must never lead to two accounts, whichever column it is in.
ALTER TABLE users ADD COLUMN email TEXT;
-- Until now the account name was the email.
UPDATE users SET email=username WHERE instr(username,'@')>0;
CREATE UNIQUE INDEX idx_users_email ON users(email) WHERE email IS NOT NULL;

CREATE TRIGGER users_login_names_insert BEFORE INSERT ON users
WHEN EXISTS(SELECT 1 FROM users WHERE email=NEW.username AND user_id<>NEW.user_id)
  OR (NEW.email IS NOT NULL AND EXISTS(SELECT 1 FROM users WHERE username=NEW.email AND user_id<>NEW.user_id))
BEGIN
    SELECT RAISE(ABORT,'login name belongs to another account');
END;
CREATE TRIGGER users_login_names_update BEFORE UPDATE OF username,email ON users
WHEN EXISTS(SELECT 1 FROM users WHERE email=NEW.username AND user_id<>NEW.user_id)
  OR (NEW.email IS NOT NULL AND EXISTS(SELECT 1 FROM users WHERE username=NEW.email AND user_id<>NEW.user_id))
BEGIN
    SELECT RAISE(ABORT,'login name belongs to another account');
END;

ALTER TABLE account_invitations ADD COLUMN email TEXT;
UPDATE account_invitations SET email=username WHERE instr(username,'@')>0;
CREATE INDEX idx_account_invitations_email ON account_invitations(email) WHERE email IS NOT NULL;
