-- +goose Up
-- What is known about newer versions of the app itself. One row.
CREATE TABLE updates (
    only_one   boolean PRIMARY KEY DEFAULT true CHECK (only_one),
    daily      boolean NOT NULL DEFAULT false,
    checked_at timestamptz,
    latest     jsonb,
    dismissed  text    NOT NULL DEFAULT ''
);
INSERT INTO updates DEFAULT VALUES;

-- +goose Down
DROP TABLE updates;
