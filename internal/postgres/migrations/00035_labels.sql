-- +goose Up
-- The labels of a card, as a JSON list such as ["bug", "milestone:beta"]. Nothing when it has none.
ALTER TABLE cards ADD COLUMN labels text;
-- To know which labels a board has, without reading its other cards.
CREATE INDEX cards_labels ON cards (board_id) WHERE labels IS NOT NULL;
-- The color of each label by its name, as JSON, and where labels are on the front of the cards.
ALTER TABLE boards ADD COLUMN labels text NOT NULL DEFAULT '[]';
ALTER TABLE boards ADD COLUMN label_place text NOT NULL DEFAULT 'under';

-- +goose Down
ALTER TABLE boards DROP COLUMN label_place;
ALTER TABLE boards DROP COLUMN labels;
DROP INDEX cards_labels;
ALTER TABLE cards DROP COLUMN labels;
