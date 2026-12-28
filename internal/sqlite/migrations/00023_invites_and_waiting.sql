-- +goose Up
-- Where an invite was sent, when Boardie did that. Only until they come in.
ALTER TABLE people ADD COLUMN invite_email text NOT NULL DEFAULT '';

-- Who agreed to which version of the terms, on a server that has some.
CREATE TABLE accepted_terms (
    person_id uuid_text NOT NULL REFERENCES people (id) ON DELETE CASCADE,
    version   text NOT NULL,
    at        timestamp NOT NULL,
    PRIMARY KEY (person_id, version)
);

-- Only for a hosted beta: who wants to come in. Every address here was confirmed.
CREATE TABLE waiting (
    id    uuid_text PRIMARY KEY NOT NULL,
    email text NOT NULL,
    at    timestamp NOT NULL
);
CREATE UNIQUE INDEX waiting_email ON waiting (lower(email));

-- +goose Down
DROP TABLE waiting;
DROP TABLE accepted_terms;
ALTER TABLE people DROP COLUMN invite_email;
