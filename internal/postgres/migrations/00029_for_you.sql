-- +goose Up
-- Cards in some lists are done. Until now, only the name of a list said so.
ALTER TABLE lists ADD COLUMN done boolean NOT NULL DEFAULT false;
UPDATE lists SET done = true WHERE lower(trim(name)) = 'done';
-- When a card got its assignee, which the history knows for those that have one already.
ALTER TABLE cards ADD COLUMN assigned_at timestamptz;
UPDATE cards SET assigned_at = coalesce((SELECT max(h.at) FROM card_history h
    WHERE h.card_id = cards.id AND (h.text LIKE 'assigned this card to %' OR h.text = 'took this card')), created_at)
WHERE assignee_person IS NOT NULL OR assignee_agent IS NOT NULL;
CREATE INDEX cards_person ON cards (assignee_person) WHERE assignee_person IS NOT NULL AND archived_at IS NULL;
CREATE INDEX cards_agent ON cards (assignee_agent) WHERE assignee_agent IS NOT NULL AND archived_at IS NULL;

-- +goose Down
DROP INDEX cards_agent;
DROP INDEX cards_person;
ALTER TABLE cards DROP COLUMN assigned_at;
ALTER TABLE lists DROP COLUMN done;
