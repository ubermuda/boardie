-- +goose Up
-- The files themselves are in a folder or in S3, under their file_key.
CREATE TABLE attachments (
    id          uuid PRIMARY KEY,
    card_id     uuid        NOT NULL,
    name        text        NOT NULL,
    size        bigint      NOT NULL,
    type        text        NOT NULL,
    has_preview boolean     NOT NULL,
    file_key    text        NOT NULL UNIQUE,
    created_at  timestamptz NOT NULL
);
CREATE INDEX attachments_card ON attachments (card_id, created_at);

-- +goose Down
DROP TABLE attachments;
