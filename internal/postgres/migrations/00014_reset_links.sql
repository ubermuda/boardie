-- +goose Up
-- Several links to choose a new password can work at the same time, so asking for another
-- one doesn't end the one before it.
CREATE TABLE reset_links (
    hash  bytea PRIMARY KEY,
    until timestamptz NOT NULL
);
INSERT INTO reset_links (hash, until) SELECT reset_hash, reset_until FROM account WHERE reset_hash IS NOT NULL AND reset_until IS NOT NULL;
ALTER TABLE account DROP COLUMN reset_hash;
ALTER TABLE account DROP COLUMN reset_until;

-- +goose Down
ALTER TABLE account ADD COLUMN reset_hash bytea;
ALTER TABLE account ADD COLUMN reset_until timestamptz;
DROP TABLE reset_links;
