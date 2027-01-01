-- +goose Up
-- The numbers that a card had on other boards before, so that its old codes still lead to it.
CREATE TABLE card_codes (
    board_id uuid_text NOT NULL REFERENCES boards (id) ON DELETE CASCADE,
    number   integer   NOT NULL,
    card_id  uuid_text NOT NULL REFERENCES cards (id) ON DELETE CASCADE,
    PRIMARY KEY (board_id, number)
);
CREATE INDEX card_codes_card ON card_codes (card_id);

-- +goose Down
DROP TABLE card_codes;
