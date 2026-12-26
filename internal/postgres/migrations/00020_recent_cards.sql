-- +goose Up
-- A list can show only its last cards, or those of the last days. 0 shows all of them.
ALTER TABLE lists ADD COLUMN show_last integer NOT NULL DEFAULT 0;
ALTER TABLE lists ADD COLUMN show_days boolean NOT NULL DEFAULT false;
-- When a card came into its list, which the history knows for those that are there already.
ALTER TABLE cards ADD COLUMN in_list_since timestamptz;
UPDATE cards SET in_list_since = coalesce((SELECT max(h.at) FROM card_history h
    WHERE h.card_id = cards.id AND (h.text LIKE 'moved this card to %' OR h.text = 'restored this card')), created_at);
ALTER TABLE cards ALTER COLUMN in_list_since SET NOT NULL;

-- +goose Down
ALTER TABLE cards DROP COLUMN in_list_since;
ALTER TABLE lists DROP COLUMN show_days;
ALTER TABLE lists DROP COLUMN show_last;
