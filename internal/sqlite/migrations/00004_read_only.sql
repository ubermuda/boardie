-- +goose Up
-- Agents and scripts that can look at the boards, but not change anything. What was
-- connected before keeps the access it has.
ALTER TABLE agents ADD COLUMN read_only boolean NOT NULL DEFAULT false;

-- +goose Down
ALTER TABLE agents DROP COLUMN read_only;
