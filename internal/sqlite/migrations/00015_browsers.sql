-- +goose Up
-- How a browser became somebody who has no way to sign in yet. A trusted one may add the
-- first, and one that only picked the name asks the owner.
CREATE TABLE browsers (
    id        uuid_text PRIMARY KEY NOT NULL,
    -- What the session of the browser goes by.
    browser   text NOT NULL,
    person_id uuid_text NOT NULL REFERENCES people (id) ON DELETE CASCADE,
    -- Such as Firefox on Windows, for the owner.
    name      text NOT NULL,
    -- trusted, asking, or refused.
    state     text NOT NULL,
    at        timestamp NOT NULL,
    UNIQUE (browser, person_id)
);
CREATE INDEX browsers_person ON browsers (person_id);

-- +goose Down
DROP TABLE browsers;
