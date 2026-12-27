-- +goose Up
-- What each event holds texts of, to find them quickly once that is deleted.
CREATE TABLE event_things (
    owner_id uuid_text NOT NULL,
    seq      integer   NOT NULL,
    thing_id uuid_text NOT NULL,
    PRIMARY KEY (owner_id, seq, thing_id),
    FOREIGN KEY (owner_id, seq) REFERENCES events (owner_id, seq) ON DELETE CASCADE
) WITHOUT ROWID;
CREATE INDEX event_things_thing ON event_things (thing_id);
INSERT INTO event_things (owner_id, seq, thing_id)
SELECT owner_id, seq, payload ->> 'cardId' FROM events WHERE payload ->> 'cardId' IS NOT NULL
UNION
SELECT owner_id, seq, c.value ->> 'id' FROM events, json_each(payload, '$.changes') c
WHERE c.type = 'object' AND c.value ->> 'value' IS NOT NULL AND c.value ->> 'kind' IN ('card', 'description', 'checklist', 'item', 'comment', 'attachment');

-- +goose Down
DROP TABLE event_things;
