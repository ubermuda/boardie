-- +goose Up
-- To see quickly whether events of a board are still kept.
CREATE INDEX events_board ON events (owner_id, (payload ->> 'boardId'));

-- +goose Down
DROP INDEX events_board;
