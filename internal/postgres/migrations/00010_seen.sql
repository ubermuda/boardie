-- +goose Up
-- What agents and scripts did starts as not seen, until somebody has the board
-- in front or closes the message about it. What is already there isn't told.
ALTER TABLE events ADD COLUMN seen boolean NOT NULL DEFAULT true;
CREATE INDEX events_unseen ON events (owner_id, seq) WHERE NOT seen;

-- +goose Down
DROP INDEX events_unseen;
ALTER TABLE events DROP COLUMN seen;
