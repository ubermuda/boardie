-- +goose Up
CREATE TABLE links (
    id         uuid_text PRIMARY KEY NOT NULL,
    card_id    uuid_text NOT NULL REFERENCES cards (id) ON DELETE CASCADE,
    url        text      NOT NULL,
    name       text      NOT NULL,
    created_at timestamp NOT NULL
);
CREATE INDEX links_card ON links (card_id, created_at);

-- +goose Down
DROP TABLE links;
