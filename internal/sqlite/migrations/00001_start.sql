-- +goose Up
-- The same tables and columns as in PostgreSQL. Two types are only for the
-- code: a uuid_text is a core.ID, and a timestamp holds microseconds.

-- One row per owner. Events are numbered in the order they are saved.
CREATE TABLE streams (
    owner_id uuid_text PRIMARY KEY NOT NULL,
    seq      integer NOT NULL DEFAULT 0
) WITHOUT ROWID;

CREATE TABLE events (
    owner_id   uuid_text NOT NULL,
    seq        integer   NOT NULL,
    payload    text      NOT NULL,
    created_at timestamp NOT NULL,
    PRIMARY KEY (owner_id, seq)
);
CREATE INDEX events_created_at ON events (created_at);

CREATE TABLE boards (
    id          uuid_text PRIMARY KEY NOT NULL,
    owner_id    uuid_text NOT NULL,
    name        text      NOT NULL,
    color       text      NOT NULL,
    created_at  timestamp NOT NULL,
    archived_at timestamp,
    code        text      NOT NULL DEFAULT '',
    last_card   integer   NOT NULL DEFAULT 0
);
CREATE INDEX boards_owner ON boards (owner_id);

-- Every code a board has or had. Links with an earlier one keep working, so no
-- other board of the same owner can take it.
CREATE TABLE board_codes (
    owner_id uuid_text NOT NULL,
    code     text      NOT NULL,
    board_id uuid_text NOT NULL REFERENCES boards (id) ON DELETE CASCADE,
    PRIMARY KEY (owner_id, code)
);
CREATE INDEX board_codes_board ON board_codes (board_id);

CREATE TABLE lists (
    id          uuid_text PRIMARY KEY NOT NULL,
    board_id    uuid_text NOT NULL REFERENCES boards (id) ON DELETE CASCADE,
    name        text      NOT NULL,
    color       text      NOT NULL,
    card_limit  integer   NOT NULL,
    collapsed   boolean   NOT NULL,
    position    text      NOT NULL,
    archived_at timestamp
);
CREATE INDEX lists_board ON lists (board_id);

CREATE TABLE cards (
    id               uuid_text PRIMARY KEY NOT NULL,
    board_id         uuid_text NOT NULL REFERENCES boards (id) ON DELETE CASCADE,
    list_id          uuid_text NOT NULL REFERENCES lists (id) ON DELETE CASCADE,
    title            text      NOT NULL,
    description      text      NOT NULL,
    position         text      NOT NULL,
    items_done       integer   NOT NULL DEFAULT 0,
    items_total      integer   NOT NULL DEFAULT 0,
    comment_count    integer   NOT NULL DEFAULT 0,
    attachment_count integer   NOT NULL DEFAULT 0,
    created_at       timestamp NOT NULL,
    archived_at      timestamp,
    number           integer   NOT NULL
);
CREATE INDEX cards_board ON cards (board_id) WHERE archived_at IS NULL;
CREATE INDEX cards_board_archived ON cards (board_id, archived_at) WHERE archived_at IS NOT NULL;
CREATE INDEX cards_list ON cards (list_id, position);
CREATE UNIQUE INDEX cards_number ON cards (board_id, number);

CREATE TABLE checklists (
    id       uuid_text PRIMARY KEY NOT NULL,
    card_id  uuid_text NOT NULL REFERENCES cards (id) ON DELETE CASCADE,
    name     text      NOT NULL,
    position text      NOT NULL
);
CREATE INDEX checklists_card ON checklists (card_id);

CREATE TABLE checklist_items (
    id           uuid_text PRIMARY KEY NOT NULL,
    checklist_id uuid_text NOT NULL REFERENCES checklists (id) ON DELETE CASCADE,
    card_id      uuid_text NOT NULL REFERENCES cards (id) ON DELETE CASCADE,
    text         text      NOT NULL,
    done         boolean   NOT NULL,
    position     text      NOT NULL
);
CREATE INDEX checklist_items_card ON checklist_items (card_id);
CREATE INDEX checklist_items_checklist ON checklist_items (checklist_id);

CREATE TABLE comments (
    id               uuid_text PRIMARY KEY NOT NULL,
    card_id          uuid_text NOT NULL REFERENCES cards (id) ON DELETE CASCADE,
    author_name      text      NOT NULL,
    author_automated boolean   NOT NULL,
    text             text      NOT NULL,
    created_at       timestamp NOT NULL,
    edited_at        timestamp,
    author_agent     uuid_text,
    author_color     text      NOT NULL DEFAULT '',
    author_icon      text      NOT NULL DEFAULT ''
);
CREATE INDEX comments_card ON comments (card_id, created_at);

-- IDs are time ordered, so they also sort the history.
CREATE TABLE card_history (
    id                   uuid_text PRIMARY KEY NOT NULL,
    card_id              uuid_text NOT NULL REFERENCES cards (id) ON DELETE CASCADE,
    actor_name           text      NOT NULL,
    actor_automated      boolean   NOT NULL,
    text                 text      NOT NULL,
    at                   timestamp NOT NULL,
    previous_description text
);
CREATE INDEX card_history_card ON card_history (card_id, id);

-- An install has one account.
CREATE TABLE account (
    only_one      boolean   PRIMARY KEY NOT NULL DEFAULT true CHECK (only_one),
    owner_id      uuid_text NOT NULL UNIQUE,
    email         text      NOT NULL,
    password_hash text      NOT NULL,
    local_sign_in text      NOT NULL,
    oidc_issuer   text      NOT NULL,
    oidc_subject  text      NOT NULL,
    reset_hash    blob,
    reset_until   timestamp,
    created_at    timestamp NOT NULL
);

CREATE TABLE secrets (
    name  text PRIMARY KEY NOT NULL,
    value blob NOT NULL
);

CREATE TABLE sessions (
    token   text PRIMARY KEY NOT NULL,
    data    blob      NOT NULL,
    expires timestamp NOT NULL
);
CREATE INDEX sessions_expires ON sessions (expires);

CREATE TABLE agents (
    id             uuid_text PRIMARY KEY NOT NULL,
    owner_id       uuid_text NOT NULL,
    name           text      NOT NULL,
    kind           text      NOT NULL,
    key_hash       blob UNIQUE,
    key_ending     text      NOT NULL,
    created_at     timestamp NOT NULL,
    last_active_at timestamp,
    color          text      NOT NULL,
    icon           text      NOT NULL DEFAULT ''
);
CREATE INDEX agents_owner ON agents (owner_id);

-- Programs that ask to connect, as they registered themselves.
CREATE TABLE oauth_clients (
    id         text PRIMARY KEY NOT NULL,
    metadata   blob      NOT NULL,
    approved   boolean   NOT NULL DEFAULT false,
    created_at timestamp NOT NULL
);
CREATE INDEX oauth_clients_waiting ON oauth_clients (created_at) WHERE NOT approved;

-- What programs that are known by a web address say there. A cache.
CREATE TABLE oauth_documents (
    id         text PRIMARY KEY NOT NULL,
    domain     text      NOT NULL,
    record     blob      NOT NULL,
    expires_at timestamp NOT NULL
);
CREATE INDEX oauth_documents_domain ON oauth_documents (domain);

-- Requests waiting for the person's answer.
CREATE TABLE oauth_requests (
    id         text PRIMARY KEY NOT NULL,
    query      text      NOT NULL,
    expires_at timestamp NOT NULL
);

-- Codes and tokens, by signature: the values themselves aren't kept.
-- Disconnecting an agent removes its rows, so its access ends at once.
CREATE TABLE oauth_grants (
    kind       text      NOT NULL,
    signature  text      NOT NULL,
    request_id text      NOT NULL,
    client_id  text      NOT NULL,
    agent_id   uuid_text NOT NULL REFERENCES agents (id) ON DELETE CASCADE,
    data       blob      NOT NULL,
    active     boolean   NOT NULL DEFAULT true,
    expires_at timestamp NOT NULL,
    PRIMARY KEY (kind, signature)
);
CREATE INDEX oauth_grants_request ON oauth_grants (request_id);
CREATE INDEX oauth_grants_agent ON oauth_grants (agent_id);
CREATE INDEX oauth_grants_expires ON oauth_grants (expires_at);

CREATE TABLE oauth_challenges (
    client_id  text      NOT NULL,
    challenge  text      NOT NULL,
    expires_at timestamp NOT NULL,
    PRIMARY KEY (client_id, challenge)
);

-- The files themselves are in a folder or in S3, under their file_key.
CREATE TABLE attachments (
    id          uuid_text PRIMARY KEY NOT NULL,
    card_id     uuid_text NOT NULL,
    name        text      NOT NULL,
    size        integer   NOT NULL,
    type        text      NOT NULL,
    has_preview boolean   NOT NULL,
    file_key    text      NOT NULL UNIQUE,
    created_at  timestamp NOT NULL
);
CREATE INDEX attachments_card ON attachments (card_id, created_at);

-- What is known about newer versions of the app itself. One row.
CREATE TABLE updates (
    only_one   boolean PRIMARY KEY NOT NULL DEFAULT true CHECK (only_one),
    daily      boolean NOT NULL DEFAULT false,
    checked_at timestamp,
    latest     blob,
    dismissed  text    NOT NULL DEFAULT ''
);
INSERT INTO updates DEFAULT VALUES;

-- +goose Down
DROP TABLE updates;
DROP TABLE attachments;
DROP TABLE oauth_challenges;
DROP TABLE oauth_grants;
DROP TABLE oauth_requests;
DROP TABLE oauth_documents;
DROP TABLE oauth_clients;
DROP TABLE agents;
DROP TABLE sessions;
DROP TABLE secrets;
DROP TABLE account;
DROP TABLE card_history;
DROP TABLE comments;
DROP TABLE checklist_items;
DROP TABLE checklists;
DROP TABLE cards;
DROP TABLE lists;
DROP TABLE board_codes;
DROP TABLE boards;
DROP TABLE events;
DROP TABLE streams;
