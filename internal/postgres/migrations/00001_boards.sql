-- +goose Up
-- One row per owner. Writers lock it, so events are numbered in commit order.
CREATE TABLE streams (
    owner_id uuid PRIMARY KEY,
    seq      bigint NOT NULL DEFAULT 0
);

CREATE TABLE events (
    owner_id   uuid        NOT NULL,
    seq        bigint      NOT NULL,
    payload    jsonb       NOT NULL,
    created_at timestamptz NOT NULL,
    PRIMARY KEY (owner_id, seq)
);
CREATE INDEX events_created_at ON events (created_at);

CREATE TABLE boards (
    id          uuid PRIMARY KEY,
    owner_id    uuid        NOT NULL,
    name        text        NOT NULL,
    color       text        NOT NULL,
    created_at  timestamptz NOT NULL,
    archived_at timestamptz
);
CREATE INDEX boards_owner ON boards (owner_id);

-- Positions are compared byte by byte, as the web app does.
CREATE TABLE lists (
    id          uuid PRIMARY KEY,
    board_id    uuid    NOT NULL REFERENCES boards ON DELETE CASCADE,
    name        text    NOT NULL,
    color       text    NOT NULL,
    card_limit  integer NOT NULL,
    collapsed   boolean NOT NULL,
    position    text COLLATE "C" NOT NULL,
    archived_at timestamptz
);
CREATE INDEX lists_board ON lists (board_id);

CREATE TABLE cards (
    id               uuid PRIMARY KEY,
    board_id         uuid        NOT NULL REFERENCES boards ON DELETE CASCADE,
    list_id          uuid        NOT NULL REFERENCES lists ON DELETE CASCADE,
    title            text        NOT NULL,
    description      text        NOT NULL,
    position         text COLLATE "C" NOT NULL,
    items_done       integer     NOT NULL DEFAULT 0,
    items_total      integer     NOT NULL DEFAULT 0,
    comment_count    integer     NOT NULL DEFAULT 0,
    attachment_count integer     NOT NULL DEFAULT 0,
    created_at       timestamptz NOT NULL,
    archived_at      timestamptz
);
CREATE INDEX cards_board ON cards (board_id) WHERE archived_at IS NULL;
CREATE INDEX cards_board_archived ON cards (board_id, archived_at) WHERE archived_at IS NOT NULL;
CREATE INDEX cards_list ON cards (list_id, position);

CREATE TABLE checklists (
    id       uuid PRIMARY KEY,
    card_id  uuid NOT NULL REFERENCES cards ON DELETE CASCADE,
    name     text NOT NULL,
    position text COLLATE "C" NOT NULL
);
CREATE INDEX checklists_card ON checklists (card_id);

CREATE TABLE checklist_items (
    id           uuid PRIMARY KEY,
    checklist_id uuid    NOT NULL REFERENCES checklists ON DELETE CASCADE,
    card_id      uuid    NOT NULL REFERENCES cards ON DELETE CASCADE,
    text         text    NOT NULL,
    done         boolean NOT NULL,
    position     text COLLATE "C" NOT NULL
);
CREATE INDEX checklist_items_card ON checklist_items (card_id);
CREATE INDEX checklist_items_checklist ON checklist_items (checklist_id);

CREATE TABLE comments (
    id               uuid PRIMARY KEY,
    card_id          uuid        NOT NULL REFERENCES cards ON DELETE CASCADE,
    author_name      text        NOT NULL,
    author_automated boolean     NOT NULL,
    text             text        NOT NULL,
    created_at       timestamptz NOT NULL,
    edited_at        timestamptz
);
CREATE INDEX comments_card ON comments (card_id, created_at);

-- IDs are time ordered, so they also sort the history.
CREATE TABLE card_history (
    id                   uuid PRIMARY KEY,
    card_id              uuid        NOT NULL REFERENCES cards ON DELETE CASCADE,
    actor_name           text        NOT NULL,
    actor_automated      boolean     NOT NULL,
    text                 text        NOT NULL,
    at                   timestamptz NOT NULL,
    previous_description text
);
CREATE INDEX card_history_card ON card_history (card_id, id);

-- +goose Down
DROP TABLE card_history, comments, checklist_items, checklists, cards, lists, boards, events, streams;
