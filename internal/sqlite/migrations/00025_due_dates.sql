-- +goose Up
-- The day a card is due, such as 2027-01-15. It has no time, so it is the same day everywhere.
ALTER TABLE cards ADD COLUMN due text;
-- Those that nobody has are on the page with their cards of everyone on the board.
CREATE INDEX cards_due ON cards (board_id) WHERE due IS NOT NULL AND assignee_person IS NULL AND assignee_agent IS NULL AND archived_at IS NULL;
-- What the front of the cards on a board shows, in this order, and how many days ahead is soon.
ALTER TABLE boards ADD COLUMN card_front text NOT NULL DEFAULT '-description checklist comments -attachments due';
ALTER TABLE boards ADD COLUMN due_soon integer NOT NULL DEFAULT 7;

-- +goose Down
ALTER TABLE boards DROP COLUMN due_soon;
ALTER TABLE boards DROP COLUMN card_front;
DROP INDEX cards_due;
ALTER TABLE cards DROP COLUMN due;
