-- +goose Up
-- How many people can be on the whole server. No row is no limit.
CREATE TABLE seats (
    only_one boolean PRIMARY KEY NOT NULL DEFAULT true CHECK (only_one),
    total    integer NOT NULL CHECK (total >= 0)
);

-- +goose Down
DROP TABLE seats;
