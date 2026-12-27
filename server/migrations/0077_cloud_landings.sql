-- Preserve the existing app route and its constraint for old referral links.
ALTER TABLE biz_links ADD COLUMN public_path TEXT
    CHECK (public_path IS NULL OR (public_path GLOB '/cloud/*' AND substr(public_path,-1)='/'));
