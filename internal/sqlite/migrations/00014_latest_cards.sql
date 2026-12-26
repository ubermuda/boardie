-- +goose Up
-- The last cards that came into a list are read without going through all of them.
CREATE INDEX cards_latest ON cards (list_id, in_list_since, id) WHERE archived_at IS NULL;

-- +goose Down
DROP INDEX cards_latest;
