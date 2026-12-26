-- +goose Up
-- Each card keeps its last 100 earlier descriptions, which were kept forever. Only
-- the older texts go: every line of the history stays.
UPDATE card_history SET previous_description = NULL WHERE id IN (
    SELECT id FROM (
        SELECT id, row_number() OVER (PARTITION BY card_id ORDER BY id DESC) AS n
        FROM card_history WHERE previous_description IS NOT NULL
    ) AS kept WHERE n > 100
);
CREATE INDEX card_history_descriptions ON card_history (card_id, id) WHERE previous_description IS NOT NULL;

-- +goose Down
DROP INDEX card_history_descriptions;
