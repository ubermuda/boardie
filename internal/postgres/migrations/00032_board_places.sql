-- +goose Up
-- Where a person put a board among theirs, from 1. 0 is a board they never placed, which
-- comes after the others.
ALTER TABLE board_people ADD COLUMN place integer NOT NULL DEFAULT 0;

-- +goose Down
ALTER TABLE board_people DROP COLUMN place;
