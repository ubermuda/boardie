-- +goose Up
-- Several people can use one install, each with their own boards. The first one owns
-- the install, and has its owner_id as their own ID.
CREATE TABLE people (
    id             uuid_text PRIMARY KEY NOT NULL,
    owner_id       uuid_text NOT NULL,
    name           text NOT NULL,
    -- Off until the owner has said what their name is.
    named          boolean NOT NULL,
    color          text NOT NULL,
    -- Which picture they have, or nothing. It is in the table pictures.
    picture        text NOT NULL DEFAULT '',
    email          text NOT NULL,
    password_hash  text NOT NULL,
    oidc_issuer    text NOT NULL,
    oidc_subject   text NOT NULL,
    -- Goes up to end all their sessions.
    round          integer NOT NULL DEFAULT 0,
    -- Only for somebody who was invited and hasn't come in yet.
    invite_hash    blob UNIQUE,
    invite_until   timestamp,
    created_at     timestamp NOT NULL,
    last_active_at timestamp,
    -- Somebody who was removed stays, for the name next to what they did.
    removed_at     timestamp
);
CREATE UNIQUE INDEX people_email ON people (lower(email)) WHERE email <> '';
CREATE UNIQUE INDEX people_oidc ON people (oidc_issuer, oidc_subject) WHERE oidc_subject <> '';
INSERT INTO people (id, owner_id, name, named, color, email, password_hash, oidc_issuer, oidc_subject, created_at)
SELECT owner_id, owner_id, 'Owner', false, 'blue', email, password_hash, oidc_issuer, oidc_subject, created_at FROM account;
ALTER TABLE account DROP COLUMN email;
ALTER TABLE account DROP COLUMN password_hash;
ALTER TABLE account DROP COLUMN oidc_issuer;
ALTER TABLE account DROP COLUMN oidc_subject;

CREATE TABLE pictures (
    person_id uuid_text PRIMARY KEY NOT NULL REFERENCES people (id) ON DELETE CASCADE,
    data      blob NOT NULL
);

-- Who sees a board, and what they may do there: read, write, or admin.
CREATE TABLE board_people (
    board_id  uuid_text NOT NULL REFERENCES boards (id) ON DELETE CASCADE,
    person_id uuid_text NOT NULL REFERENCES people (id) ON DELETE CASCADE,
    role      text NOT NULL,
    PRIMARY KEY (board_id, person_id)
);
CREATE INDEX board_people_person ON board_people (person_id);
INSERT INTO board_people (board_id, person_id, role) SELECT b.id, p.id, 'admin' FROM boards b JOIN people p ON p.id = b.owner_id;

-- An agent or script belongs to a person.
DROP INDEX agents_owner;
ALTER TABLE agents RENAME COLUMN owner_id TO person_id;
CREATE INDEX agents_person ON agents (person_id);

-- Whose comment or change it is. For an agent or script, whose agent it was.
ALTER TABLE comments ADD COLUMN author_person uuid_text;
UPDATE comments SET author_person = (SELECT owner_id FROM account);
ALTER TABLE card_history ADD COLUMN actor_person uuid_text;
UPDATE card_history SET actor_person = (SELECT owner_id FROM account);

CREATE TABLE person_links (
    hash      blob PRIMARY KEY NOT NULL,
    person_id uuid_text NOT NULL REFERENCES people (id) ON DELETE CASCADE,
    until     timestamp NOT NULL
);
INSERT INTO person_links (hash, person_id, until) SELECT hash, owner_id, until FROM reset_links, account;
DROP TABLE reset_links;
ALTER TABLE person_links RENAME TO reset_links;
CREATE INDEX reset_links_person ON reset_links (person_id);

-- What each person hasn't seen yet, instead of one mark for everybody.
CREATE TABLE unseen (
    person_id uuid_text NOT NULL REFERENCES people (id) ON DELETE CASCADE,
    board_id  uuid_text NOT NULL,
    owner_id  uuid_text NOT NULL,
    seq       integer NOT NULL,
    PRIMARY KEY (person_id, board_id, seq),
    FOREIGN KEY (owner_id, seq) REFERENCES events (owner_id, seq) ON DELETE CASCADE
);
CREATE INDEX unseen_event ON unseen (owner_id, seq);
INSERT INTO unseen (person_id, board_id, owner_id, seq)
SELECT p.id, payload ->> 'boardId', e.owner_id, e.seq FROM events e JOIN people p ON p.id = e.owner_id WHERE NOT e.seen AND payload ->> 'boardId' IS NOT NULL;
DROP INDEX events_unseen;
ALTER TABLE events DROP COLUMN seen;

-- Events now say which person did something, and who else than the people on the board they are for.
UPDATE events SET payload = json_set(payload, '$.actor.personId', owner_id);
UPDATE events SET payload = json_set(payload, '$.actor.for', 'Owner') WHERE payload ->> '$.actor.automated' = 1;
UPDATE events SET payload = json_set(payload, '$.to', json_array(owner_id)) WHERE payload ->> 'boardId' IS NULL OR payload ->> 'type' = 'activity.seen';

-- +goose Down
ALTER TABLE events ADD COLUMN seen boolean NOT NULL DEFAULT true;
UPDATE events SET seen = false WHERE EXISTS (SELECT 1 FROM unseen u WHERE u.owner_id = events.owner_id AND u.seq = events.seq AND u.person_id = events.owner_id);
CREATE INDEX events_unseen ON events (owner_id, seq) WHERE NOT seen;
DROP TABLE unseen;
DROP TABLE reset_links;
CREATE TABLE reset_links (
    hash  blob PRIMARY KEY NOT NULL,
    until timestamp NOT NULL
);
ALTER TABLE card_history DROP COLUMN actor_person;
ALTER TABLE comments DROP COLUMN author_person;
DROP INDEX agents_person;
DELETE FROM agents WHERE person_id NOT IN (SELECT owner_id FROM account);
ALTER TABLE agents RENAME COLUMN person_id TO owner_id;
CREATE INDEX agents_owner ON agents (owner_id);
DROP TABLE board_people;
DROP TABLE pictures;
ALTER TABLE account ADD COLUMN email text NOT NULL DEFAULT '';
ALTER TABLE account ADD COLUMN password_hash text NOT NULL DEFAULT '';
ALTER TABLE account ADD COLUMN oidc_issuer text NOT NULL DEFAULT '';
ALTER TABLE account ADD COLUMN oidc_subject text NOT NULL DEFAULT '';
UPDATE account SET (email, password_hash, oidc_issuer, oidc_subject) =
    (SELECT p.email, p.password_hash, p.oidc_issuer, p.oidc_subject FROM people p WHERE p.id = account.owner_id);
DROP TABLE people;
