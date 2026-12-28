-- +goose Up
-- What each event holds texts of, to find them quickly once that is deleted.
CREATE TABLE event_things (
    owner_id uuid   NOT NULL,
    seq      bigint NOT NULL,
    thing_id uuid   NOT NULL,
    PRIMARY KEY (owner_id, seq, thing_id),
    FOREIGN KEY (owner_id, seq) REFERENCES events (owner_id, seq) ON DELETE CASCADE
);
CREATE INDEX event_things_thing ON event_things (thing_id);
INSERT INTO event_things (owner_id, seq, thing_id)
SELECT owner_id, seq, (payload->>'cardId')::uuid FROM events WHERE payload->>'cardId' IS NOT NULL
UNION
SELECT owner_id, seq, (c->>'id')::uuid
FROM events, jsonb_array_elements(CASE jsonb_typeof(payload->'changes') WHEN 'array' THEN payload->'changes' ELSE '[]' END) c
WHERE c->>'value' IS NOT NULL AND c->>'kind' IN ('card', 'description', 'checklist', 'item', 'comment', 'attachment');

-- +goose Down
DROP TABLE event_things;
