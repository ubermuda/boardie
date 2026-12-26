-- +goose Up
-- Agents and scripts that are refused everywhere until the owner resumes them.
ALTER TABLE agents ADD COLUMN paused boolean NOT NULL DEFAULT false;

-- +goose Down
ALTER TABLE agents DROP COLUMN paused;
