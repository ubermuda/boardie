-- +goose Up
-- The names are those of access.Colors, in the same order.
ALTER TABLE agents ADD COLUMN color text NOT NULL DEFAULT '';
UPDATE agents a SET color = (ARRAY['blue', 'amber', 'green', 'rose', 'violet', 'teal', 'orange', 'lime'])[(n.i - 1) % 8 + 1]
FROM (SELECT id, row_number() OVER (PARTITION BY owner_id ORDER BY created_at, id) AS i FROM agents) n
WHERE n.id = a.id;
ALTER TABLE agents ALTER COLUMN color DROP DEFAULT;

-- A comment keeps who wrote it after the agent is renamed or disconnected. For
-- the ones from before, the name is all there is to go by.
ALTER TABLE comments ADD COLUMN author_agent uuid, ADD COLUMN author_color text NOT NULL DEFAULT '';
UPDATE comments m SET author_agent = a.id, author_color = a.color
FROM agents a, cards c, boards b
WHERE m.author_automated AND c.id = m.card_id AND b.id = c.board_id AND a.owner_id = b.owner_id AND a.name = m.author_name;
UPDATE comments SET author_color = (ARRAY['blue', 'amber', 'green', 'rose', 'violet', 'teal', 'orange', 'lime'])[abs(hashtext(author_name) % 8) + 1]
WHERE author_automated AND author_color = '';

-- +goose Down
ALTER TABLE comments DROP COLUMN author_agent, DROP COLUMN author_color;
ALTER TABLE agents DROP COLUMN color;
