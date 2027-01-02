-- +goose Up
-- What people saved to filter a board by, as a JSON list in their order.
ALTER TABLE boards ADD COLUMN views text NOT NULL DEFAULT '[]';

-- +goose Down
ALTER TABLE boards DROP COLUMN views;
