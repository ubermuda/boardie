-- +goose Up
-- Somebody can turn off the message about what changed while they were away.
ALTER TABLE people ADD COLUMN quiet boolean NOT NULL DEFAULT false;

-- +goose Down
ALTER TABLE people DROP COLUMN quiet;
