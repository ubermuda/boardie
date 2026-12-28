-- +goose Up
CREATE TABLE links (
    id         uuid PRIMARY KEY,
    card_id    uuid        NOT NULL REFERENCES cards ON DELETE CASCADE,
    url        text        NOT NULL,
    name       text        NOT NULL,
    created_at timestamptz NOT NULL
);
CREATE INDEX links_card ON links (card_id, created_at);

-- +goose Down
DROP TABLE links;
