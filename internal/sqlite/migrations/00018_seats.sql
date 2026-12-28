-- +goose Up
-- How many people can be on the whole server. No row is no limit.
CREATE TABLE seats (
    only_one boolean PRIMARY KEY NOT NULL DEFAULT true CHECK (only_one),
    total    integer NOT NULL CHECK (total >= 0)
);

-- Who invited them, since this is counted. Nobody for the owner, and for those from before.
ALTER TABLE people ADD COLUMN invited_by uuid_text;

-- +goose Down
ALTER TABLE people DROP COLUMN invited_by;
DROP TABLE seats;
