-- +goose Up
-- Agents and scripts from a browser that only picked the person's name. They are paused once
-- the person has a password.
ALTER TABLE agents ADD COLUMN picked boolean NOT NULL DEFAULT false;

-- +goose Down
ALTER TABLE agents DROP COLUMN picked;
