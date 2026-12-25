-- +goose Up
-- A board has a code, such as HOME, and its cards are HOME-1, HOME-2, and so on.
-- 00008 gives a code to boards from before; it is in Go, to do it as for new ones.
ALTER TABLE boards ADD COLUMN code text NOT NULL DEFAULT '', ADD COLUMN last_card integer NOT NULL DEFAULT 0;

-- Every code a board has or had. Links with an earlier one keep working, so no
-- other board of the same owner can take it.
CREATE TABLE board_codes (
    owner_id uuid NOT NULL,
    code     text NOT NULL,
    board_id uuid NOT NULL REFERENCES boards ON DELETE CASCADE,
    PRIMARY KEY (owner_id, code)
);
CREATE INDEX board_codes_board ON board_codes (board_id);

ALTER TABLE cards ADD COLUMN number integer NOT NULL DEFAULT 0;
UPDATE cards c SET number = n.number
FROM (SELECT id, row_number() OVER (PARTITION BY board_id ORDER BY created_at, id) AS number FROM cards) n
WHERE n.id = c.id;
ALTER TABLE cards ALTER COLUMN number DROP DEFAULT;
CREATE UNIQUE INDEX cards_number ON cards (board_id, number);
-- last_card only goes up, so the number of a deleted card is never used again.
UPDATE boards b SET last_card = coalesce((SELECT max(number) FROM cards c WHERE c.board_id = b.id), 0);

-- +goose Down
ALTER TABLE cards DROP COLUMN number;
DROP TABLE board_codes;
ALTER TABLE boards DROP COLUMN code, DROP COLUMN last_card;
