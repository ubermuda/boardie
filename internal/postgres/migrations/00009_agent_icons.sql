-- +goose Up
-- Empty means that nobody chose one, and the app isn't known yet. It is filled
-- in when the agent next says what it is.
ALTER TABLE agents ADD COLUMN icon text NOT NULL DEFAULT '';
ALTER TABLE comments ADD COLUMN author_icon text NOT NULL DEFAULT '';

-- +goose Down
ALTER TABLE comments DROP COLUMN author_icon;
ALTER TABLE agents DROP COLUMN icon;
