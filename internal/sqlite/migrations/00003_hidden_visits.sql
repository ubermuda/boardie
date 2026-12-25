-- +goose Up
-- Whether visits count as local when Docker hides where they come from. Off
-- until the owner chooses it, so an update never lets anyone new in.
ALTER TABLE account ADD COLUMN hidden_is_local boolean NOT NULL DEFAULT false;

-- +goose Down
ALTER TABLE account DROP COLUMN hidden_is_local;
