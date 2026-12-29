-- name: LockStream :exec
INSERT INTO streams (owner_id) VALUES ($1)
ON CONFLICT (owner_id) DO UPDATE SET seq = streams.seq;

-- name: NextSeq :one
INSERT INTO streams (owner_id, seq) VALUES ($1, 1)
ON CONFLICT (owner_id) DO UPDATE SET seq = streams.seq + 1
RETURNING seq;

-- name: LastSeq :one
SELECT coalesce(max(seq), 0)::bigint FROM streams WHERE owner_id = $1;

-- name: InsertEvent :exec
-- Also tells who listens. PostgreSQL delivers that when the transaction commits, and never if it doesn't.
INSERT INTO events (owner_id, seq, payload, created_at) VALUES ($1, $2, $3, $4)
RETURNING pg_notify('events', owner_id::text || ' ' || seq);

-- name: NotifyEvent :exec
SELECT pg_notify('events', sqlc.arg(payload)::text);

-- name: EventsSince :many
-- Stops once they are large together. The first one always comes.
SELECT payload FROM (
    SELECT e.payload, e.seq, sum(length(e.payload::text)) OVER (ORDER BY e.seq) - length(e.payload::text) AS before
    FROM (SELECT payload, seq FROM events WHERE owner_id = $1 AND seq > $2 ORDER BY seq LIMIT $3) e
) s WHERE s.before < sqlc.arg(size)::bigint ORDER BY s.seq;

-- name: InsertEventThings :exec
INSERT INTO event_things (owner_id, seq, thing_id)
SELECT sqlc.arg(owner_id), sqlc.arg(seq), unnest(sqlc.arg(ids)::uuid[]);

-- name: EventsAbout :many
-- Those that hold one of some things.
SELECT DISTINCT seq FROM event_things
WHERE thing_id = ANY(sqlc.arg(ids)::uuid[]) AND owner_id = sqlc.arg(owner_id) AND seq < sqlc.arg(before);

-- name: Event :one
SELECT payload FROM events WHERE owner_id = sqlc.arg(owner_id) AND seq = sqlc.arg(seq);

-- name: UpdateEvent :exec
UPDATE events SET payload = sqlc.arg(payload) WHERE owner_id = sqlc.arg(owner_id) AND seq = sqlc.arg(seq);

-- name: EventsTold :many
SELECT (payload - 'changes')::jsonb AS payload FROM events
WHERE owner_id = $1 AND seq > sqlc.arg(after) AND seq < sqlc.arg(before) AND payload->>'boardId' = sqlc.arg(board)::text AND payload ? 'did'
ORDER BY seq DESC LIMIT $2;

-- name: InsertUnseen :exec
-- For everyone on the board but one.
INSERT INTO unseen (person_id, board_id, owner_id, seq)
SELECT m.person_id, m.board_id, sqlc.arg(owner_id), sqlc.arg(seq) FROM board_people m
WHERE m.board_id = sqlc.arg(board_id) AND m.person_id <> sqlc.arg(except_person);

-- name: EventsUnseen :many
SELECT (e.payload - 'changes')::jsonb AS payload FROM unseen u JOIN events e ON e.owner_id = u.owner_id AND e.seq = u.seq
WHERE u.person_id = sqlc.arg(person_id) AND u.board_id = sqlc.arg(board_id)
ORDER BY u.seq DESC LIMIT sqlc.arg(max);

-- name: SeeEvents :execrows
DELETE FROM unseen WHERE person_id = sqlc.arg(person_id) AND board_id = sqlc.arg(board_id) AND seq > sqlc.arg(after) AND seq <= sqlc.arg(through);

-- name: ForgetUnseen :exec
DELETE FROM unseen WHERE person_id = sqlc.arg(person_id) AND board_id = sqlc.arg(board_id);

-- name: PruneEvents :exec
DELETE FROM events WHERE created_at < $1;

-- name: Boards :many
SELECT b.id, b.code, b.name, b.color, b.created_at, m.role, m.place,
       coalesce((SELECT array_agg(n.cards ORDER BY n.position)
                 FROM (SELECT l.position, (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
                       FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL) n), '{}')::int[] AS cards_per_list
FROM boards b JOIN board_people m ON m.board_id = b.id
WHERE m.person_id = $1 AND b.archived_at IS NULL
ORDER BY m.place = 0, m.place, b.created_at, b.id;

-- name: Board :one
SELECT b.id, b.code, b.name, b.color, b.created_at, b.archived_at, m.role FROM boards b JOIN board_people m ON m.board_id = b.id
WHERE m.person_id = $1 AND b.id = $2;

-- name: BoardPeople :many
SELECT m.board_id, m.role, sqlc.embed(p) FROM board_people m JOIN people p ON p.id = m.person_id
WHERE m.board_id = $1 ORDER BY p.created_at, p.id;

-- name: AllBoardPeople :many
-- Everyone on the boards of one person.
SELECT m.board_id, m.role, sqlc.embed(p) FROM board_people mine JOIN board_people m ON m.board_id = mine.board_id JOIN people p ON p.id = m.person_id
WHERE mine.person_id = $1 ORDER BY p.created_at, p.id;

-- name: BoardsOf :many
-- Somebody who was invited and hasn't come in yet can't manage a board.
SELECT m.board_id, CAST(m.role = 'admin' AND NOT EXISTS (
    SELECT 1 FROM board_people o JOIN people p ON p.id = o.person_id
    WHERE o.board_id = m.board_id AND o.person_id <> m.person_id AND o.role = 'admin' AND (p.invite_hash IS NULL OR p.last_active_at IS NOT NULL)) AS boolean) AS alone
FROM board_people m WHERE m.person_id = $1 ORDER BY m.board_id;

-- name: SetBoardPerson :exec
INSERT INTO board_people (board_id, person_id, role) VALUES ($1, $2, $3)
ON CONFLICT (board_id, person_id) DO UPDATE SET role = excluded.role;

-- name: PlaceBoard :exec
UPDATE board_people SET place = $3 WHERE board_id = $1 AND person_id = $2;

-- name: RemoveBoardPerson :exec
DELETE FROM board_people WHERE board_id = $1 AND person_id = $2;

-- name: BoardByCode :one
SELECT board_id FROM board_codes WHERE owner_id = $1 AND code = $2;

-- name: Codes :many
SELECT code FROM board_codes WHERE owner_id = $1;

-- name: ClaimCode :one
INSERT INTO board_codes (owner_id, code, board_id) VALUES ($1, $2, $3)
ON CONFLICT (owner_id, code) DO UPDATE SET board_id = board_codes.board_id
RETURNING board_id;

-- name: BoardLeftovers :one
SELECT EXISTS (SELECT 1 FROM events WHERE owner_id = $1 AND payload->>'boardId' = sqlc.arg(board)::text);

-- name: CardLeftovers :one
SELECT EXISTS (SELECT 1 FROM attachments WHERE card_id = $1);

-- name: InsertBoard :exec
INSERT INTO boards (id, owner_id, code, name, color, created_at) VALUES ($1, $2, $3, $4, $5, $6);

-- name: UpdateBoard :exec
UPDATE boards SET code = $2, name = $3, color = $4, archived_at = $5 WHERE id = $1;

-- name: DeleteBoard :exec
DELETE FROM boards WHERE id = $1;

-- name: Lists :many
SELECT * FROM lists WHERE board_id = $1 AND archived_at IS NULL ORDER BY position, id;

-- name: AllLists :many
-- Archived ones too.
SELECT * FROM lists WHERE board_id = $1 ORDER BY archived_at IS NOT NULL, position, id;

-- name: List :one
SELECT l.* FROM lists l JOIN board_people m ON m.board_id = l.board_id WHERE m.person_id = $1 AND l.id = $2;

-- name: InsertList :exec
INSERT INTO lists (id, board_id, name, color, card_limit, collapsed, position, show_last, show_days, done) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10);

-- name: UpdateList :exec
UPDATE lists SET name = $2, color = $3, card_limit = $4, collapsed = $5, position = $6, archived_at = $7, show_last = $8, show_days = $9, done = $10 WHERE id = $1;

-- name: CardsIn :many
SELECT id FROM cards WHERE list_id = $1 ORDER BY archived_at IS NOT NULL, position, id;

-- name: DeleteList :exec
DELETE FROM lists WHERE id = $1;

-- name: Cards :many
SELECT c.id, (b.code || '-' || c.number)::text AS code, c.board_id, c.list_id, c.title, (c.description <> '')::boolean AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.in_list_since, c.assigned_at, c.archived_at,
       c.assignee_agent, g.name AS agent_name, g.color AS agent_color, g.icon AS agent_icon, a.id AS assignee_person, a.name AS person_name, a.color AS person_color, a.picture AS person_picture
FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
    LEFT JOIN agents g ON g.id = c.assignee_agent LEFT JOIN people a ON a.id = coalesce(g.person_id, c.assignee_person)
WHERE c.board_id = $1 AND c.archived_at IS NULL AND l.archived_at IS NULL
ORDER BY c.position, c.id;

-- name: LatestCards :many
SELECT c.id, (b.code || '-' || c.number)::text AS code, c.board_id, c.list_id, c.title, (c.description <> '')::boolean AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.in_list_since, c.assigned_at, c.archived_at,
       c.assignee_agent, g.name AS agent_name, g.color AS agent_color, g.icon AS agent_icon, a.id AS assignee_person, a.name AS person_name, a.color AS person_color, a.picture AS person_picture
FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
    LEFT JOIN agents g ON g.id = c.assignee_agent LEFT JOIN people a ON a.id = coalesce(g.person_id, c.assignee_person)
WHERE c.list_id = sqlc.arg(list) AND c.archived_at IS NULL AND c.in_list_since > sqlc.arg(after)
    AND c.in_list_since <= sqlc.arg(at) AND (c.in_list_since < sqlc.arg(at) OR c.id <= sqlc.arg(id))
ORDER BY c.in_list_since DESC, c.id DESC LIMIT sqlc.arg(max);

-- name: CountCards :one
SELECT count(*) FROM cards c
WHERE c.list_id = sqlc.arg(list) AND c.archived_at IS NULL
    AND c.in_list_since <= sqlc.arg(at) AND (c.in_list_since < sqlc.arg(at) OR c.id <= sqlc.arg(id));

-- name: Card :one
SELECT c.id, (b.code || '-' || c.number)::text AS code, c.board_id, c.list_id, c.title, (c.description <> '')::boolean AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.in_list_since, c.assigned_at, c.archived_at,
       c.assignee_agent, g.name AS agent_name, g.color AS agent_color, g.icon AS agent_icon, a.id AS assignee_person, a.name AS person_name, a.color AS person_color, a.picture AS person_picture
FROM cards c JOIN boards b ON b.id = c.board_id JOIN board_people m ON m.board_id = c.board_id
    LEFT JOIN agents g ON g.id = c.assignee_agent LEFT JOIN people a ON a.id = coalesce(g.person_id, c.assignee_person)
WHERE m.person_id = $1 AND c.id = $2;

-- name: FindCards :many
-- Every word has to be somewhere on the card. Those with all of them in the title come first.
SELECT c.id, (b.code || '-' || c.number)::text AS code, c.board_id, c.list_id, c.title, (c.description <> '')::boolean AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.in_list_since, c.assigned_at, c.archived_at,
       c.assignee_agent, g.name AS agent_name, g.color AS agent_color, g.icon AS agent_icon, a.id AS assignee_person, a.name AS person_name, a.color AS person_color, a.picture AS person_picture, l.name AS list_name, b.name AS board_name
FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id JOIN board_people p ON p.board_id = c.board_id
    LEFT JOIN agents g ON g.id = c.assignee_agent LEFT JOIN people a ON a.id = coalesce(g.person_id, c.assignee_person)
WHERE p.person_id = sqlc.arg(person_id) AND (sqlc.narg(board)::uuid IS NULL OR c.board_id = sqlc.narg(board))
  AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL
  AND NOT EXISTS (SELECT 1 FROM unnest(sqlc.arg(words)::text[]) AS w(word)
    WHERE strpos(lower(c.title), w.word) = 0 AND strpos(lower(c.description), w.word) = 0
      AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND strpos(lower(m.text), w.word) > 0)
      AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND strpos(lower(i.text), w.word) > 0))
ORDER BY EXISTS (SELECT 1 FROM unnest(sqlc.arg(words)::text[]) AS w(word) WHERE strpos(lower(c.title), w.word) = 0), c.created_at DESC, c.id
LIMIT sqlc.arg(max);

-- name: Assigned :many
-- What a person, or an agent or script, has on the boards that somebody sees, with the last
-- comment. In a list for cards that are done, only when it is asked for.
SELECT c.id, (b.code || '-' || c.number)::text AS code, c.board_id, c.list_id, c.title, (c.description <> '')::boolean AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.in_list_since, c.assigned_at, c.archived_at,
       c.assignee_agent, g.name AS agent_name, g.color AS agent_color, g.icon AS agent_icon, a.id AS assignee_person, a.name AS person_name, a.color AS person_color, a.picture AS person_picture,
       l.name AS list_name, l.color AS list_color, b.name AS board_name,
       m.id AS comment_id, coalesce(left(m.text, 2001), '')::text AS comment_text, m.created_at AS comment_at, m.edited_at AS comment_edited_at,
       m.author_name, m.author_automated, m.author_agent, m.author_color, m.author_icon, m.author_person,
       p.name AS author_person_name, p.color AS author_person_color, p.picture AS author_person_picture
FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id JOIN board_people s ON s.board_id = c.board_id
    LEFT JOIN agents g ON g.id = c.assignee_agent LEFT JOIN people a ON a.id = coalesce(g.person_id, c.assignee_person)
    LEFT JOIN comments m ON m.id = (SELECT x.id FROM comments x WHERE x.card_id = c.id ORDER BY x.created_at DESC, x.id DESC LIMIT 1)
    LEFT JOIN people p ON p.id = m.author_person
WHERE s.person_id = sqlc.arg(viewer) AND (c.assignee_person = sqlc.narg(person) OR c.assignee_agent = sqlc.narg(agent))
  AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL
  AND ((sqlc.narg(list)::uuid IS NULL AND NOT l.done) OR c.list_id = sqlc.narg(list))
ORDER BY greatest(c.assigned_at, m.created_at) DESC, c.id DESC
LIMIT sqlc.arg(max);

-- name: AssignedDone :many
-- How many of them are in the lists for cards that are done.
SELECT b.id AS board_id, b.name AS board_name, l.id, l.name, l.color, count(*) AS cards
FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id JOIN board_people s ON s.board_id = c.board_id
WHERE s.person_id = sqlc.arg(viewer) AND (c.assignee_person = sqlc.narg(person) OR c.assignee_agent = sqlc.narg(agent))
  AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL AND l.done
GROUP BY b.id, l.id ORDER BY b.created_at, b.id, l.position, l.id;

-- name: Descriptions :many
SELECT id, description FROM cards WHERE list_id = $1 AND archived_at IS NULL AND description <> '';

-- name: ListComments :many
SELECT sqlc.embed(m), p.name AS person_name, p.color AS person_color, p.picture AS person_picture
FROM comments m JOIN cards c ON c.id = m.card_id LEFT JOIN people p ON p.id = m.author_person
WHERE c.list_id = $1 AND c.archived_at IS NULL ORDER BY m.created_at, m.id;

-- name: DescriptionsSize :one
SELECT (coalesce(sum(octet_length(description)), 0))::bigint FROM cards WHERE list_id = $1 AND archived_at IS NULL AND description <> '';

-- name: ListCommentsSize :one
SELECT (coalesce(sum(octet_length(m.text)), 0))::bigint FROM comments m JOIN cards c ON c.id = m.card_id
WHERE c.list_id = $1 AND c.archived_at IS NULL;

-- name: CommentsSize :one
SELECT (coalesce(sum(octet_length(text)), 0))::bigint FROM comments WHERE card_id = $1;

-- name: CardByCode :one
SELECT c.id FROM board_codes k JOIN cards c ON c.board_id = k.board_id
WHERE k.owner_id = $1 AND k.code = $2 AND c.number = $3;

-- name: InsertCard :one
WITH b AS (UPDATE boards SET last_card = last_card + 1 WHERE boards.id = sqlc.arg(board_id) RETURNING code, last_card),
     c AS (INSERT INTO cards (id, board_id, list_id, title, description, position, created_at, in_list_since, number, assignee_person, assignee_agent, assigned_at)
           SELECT sqlc.arg(id), sqlc.arg(board_id), sqlc.arg(list_id), sqlc.arg(title), sqlc.arg(description), sqlc.arg(position), sqlc.arg(created_at), sqlc.arg(in_list_since), b.last_card, sqlc.narg(assignee_person)::uuid, sqlc.narg(assignee_agent)::uuid, sqlc.narg(assigned_at)::timestamptz FROM b)
SELECT (code || '-' || last_card)::text AS code FROM b;

-- name: UpdateCard :exec
UPDATE cards SET list_id = $2, title = $3, position = $4, items_done = $5, items_total = $6,
       comment_count = $7, attachment_count = $8, archived_at = $9, assignee_person = $10, assignee_agent = $11, in_list_since = $12, assigned_at = $13
WHERE id = $1;

-- name: AssignedCards :many
-- What an agent has on a board, or a person and all their agents. Archived cards too.
SELECT c.id FROM cards c LEFT JOIN agents g ON g.id = c.assignee_agent
WHERE (c.assignee_agent = sqlc.narg(agent) OR c.assignee_person = sqlc.narg(person) OR g.person_id = sqlc.narg(person))
  AND c.board_id = sqlc.arg(board)
ORDER BY c.id;

-- name: DeleteCard :exec
DELETE FROM cards WHERE id = $1;

-- name: Description :one
SELECT description FROM cards WHERE id = $1;

-- name: SetDescription :exec
UPDATE cards SET description = $2 WHERE id = $1;

-- name: CardPositionAfter :one
SELECT coalesce(min(position COLLATE "C"), '')::text FROM cards
WHERE list_id = $1 AND position > sqlc.arg(pos)::text AND id <> $2 AND archived_at IS NULL;

-- name: LastCardPosition :one
SELECT coalesce(max(position COLLATE "C"), '')::text FROM cards WHERE list_id = $1 AND id <> $2 AND archived_at IS NULL;

-- name: ExistingCards :many
SELECT id FROM cards WHERE id = ANY(sqlc.arg(ids)::uuid[]);

-- name: Checklists :many
SELECT * FROM checklists WHERE card_id = $1 ORDER BY position, id;

-- name: Checklist :one
SELECT k.* FROM checklists k JOIN cards c ON c.id = k.card_id JOIN board_people m ON m.board_id = c.board_id
WHERE m.person_id = $1 AND k.id = $2;

-- name: InsertChecklist :exec
INSERT INTO checklists (id, card_id, name, position) VALUES ($1, $2, $3, $4);

-- name: UpdateChecklist :exec
UPDATE checklists SET name = $2 WHERE id = $1;

-- name: DeleteChecklist :exec
DELETE FROM checklists WHERE id = $1;

-- name: Items :many
SELECT * FROM checklist_items WHERE card_id = $1 ORDER BY position, id;

-- name: Item :one
SELECT i.* FROM checklist_items i JOIN cards c ON c.id = i.card_id JOIN board_people m ON m.board_id = c.board_id
WHERE m.person_id = $1 AND i.id = $2;

-- name: InsertItem :exec
INSERT INTO checklist_items (id, checklist_id, card_id, text, done, position) VALUES ($1, $2, $3, $4, $5, $6);

-- name: UpdateItem :exec
UPDATE checklist_items SET text = $2, done = $3 WHERE id = $1;

-- name: DeleteItem :exec
DELETE FROM checklist_items WHERE id = $1;

-- name: Links :many
SELECT * FROM links WHERE card_id = $1 ORDER BY created_at DESC, id DESC;

-- name: Link :one
SELECT l.* FROM links l JOIN cards c ON c.id = l.card_id JOIN board_people m ON m.board_id = c.board_id
WHERE m.person_id = $1 AND l.id = $2;

-- name: InsertLink :exec
INSERT INTO links (id, card_id, url, name, created_at) VALUES ($1, $2, $3, $4, $5);

-- name: DeleteLink :exec
DELETE FROM links WHERE id = $1;

-- name: Comments :many
SELECT sqlc.embed(m), p.name AS person_name, p.color AS person_color, p.picture AS person_picture
FROM comments m LEFT JOIN people p ON p.id = m.author_person WHERE m.card_id = $1 ORDER BY m.created_at, m.id;

-- name: Comment :one
SELECT sqlc.embed(m), p.name AS person_name, p.color AS person_color, p.picture AS person_picture
FROM comments m JOIN cards c ON c.id = m.card_id JOIN board_people b ON b.board_id = c.board_id LEFT JOIN people p ON p.id = m.author_person
WHERE b.person_id = $1 AND m.id = $2;

-- name: InsertComment :exec
INSERT INTO comments (id, card_id, author_name, author_automated, author_person, author_agent, author_color, author_icon, text, created_at)
VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10);

-- name: UpdateComment :exec
UPDATE comments SET text = $2, edited_at = $3 WHERE id = $1;

-- name: DeleteComment :exec
DELETE FROM comments WHERE id = $1;

-- name: History :many
SELECT h.id, h.card_id, h.actor_name, h.actor_automated, h.actor_person, h.text, h.at, (h.previous_description IS NOT NULL)::boolean AS has_previous,
       p.name AS person_name, p.color AS person_color, p.picture AS person_picture
FROM card_history h LEFT JOIN people p ON p.id = h.actor_person
WHERE h.card_id = $1 AND (sqlc.narg(before)::uuid IS NULL OR h.id < sqlc.narg(before)::uuid)
ORDER BY h.id DESC LIMIT sqlc.arg(max);

-- name: InsertHistory :exec
INSERT INTO card_history (id, card_id, actor_name, actor_automated, actor_person, text, at, previous_description) VALUES ($1, $2, $3, $4, $5, $6, $7, $8);

-- name: ForgetDescriptions :exec
UPDATE card_history SET previous_description = NULL
WHERE card_history.card_id = sqlc.arg(card_id) AND previous_description IS NOT NULL AND id <= (
    SELECT h.id FROM card_history h WHERE h.card_id = sqlc.arg(card_id) AND h.previous_description IS NOT NULL
    ORDER BY h.id DESC LIMIT 1 OFFSET sqlc.arg(keep)
);

-- name: PreviousDescription :one
SELECT h.card_id, h.previous_description::text AS text
FROM card_history h JOIN cards c ON c.id = h.card_id JOIN board_people m ON m.board_id = c.board_id
WHERE m.person_id = $1 AND h.id = $2 AND h.previous_description IS NOT NULL;

-- name: Archived :many
-- Only what this person can bring back.
SELECT kind::text, id::uuid, code::text, name::text, board_id::uuid, board_name::text, list_name::text, count::int, earlier::int, earlier_names::text[], archived_at::timestamptz FROM (
    SELECT 'card' AS kind, c.id, b.code || '-' || c.number AS code, c.title AS name, b.id AS board_id, b.name AS board_name, l.name AS list_name, 0 AS count, 0 AS earlier, '{}'::text[] AS earlier_names, c.archived_at
    FROM cards c JOIN boards b ON b.id = c.board_id JOIN lists l ON l.id = c.list_id JOIN board_people p ON p.board_id = b.id
    WHERE p.person_id = $1 AND p.role <> 'read' AND c.archived_at IS NOT NULL
    UNION ALL
    SELECT 'list', l.id, '', l.name, b.id, b.name, '',
           (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL),
           (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL),
           ARRAY(SELECT c.title FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL ORDER BY c.archived_at DESC, c.id LIMIT 3), l.archived_at
    FROM lists l JOIN boards b ON b.id = l.board_id JOIN board_people p ON p.board_id = b.id
    WHERE p.person_id = $1 AND p.role <> 'read' AND l.archived_at IS NOT NULL
    UNION ALL
    SELECT 'board', b.id, b.code, b.name, b.id, b.name, '',
           (SELECT count(*) FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL), 0, '{}', b.archived_at
    FROM boards b JOIN board_people p ON p.board_id = b.id
    WHERE p.person_id = $1 AND p.role = 'admin' AND b.archived_at IS NOT NULL
) a
WHERE (sqlc.arg(only_kind)::text = '' OR kind = sqlc.arg(only_kind)) AND archived_at < sqlc.arg(before)::timestamptz
ORDER BY archived_at DESC LIMIT sqlc.arg(max);

-- name: RenameAuthor :exec
UPDATE comments SET author_name = $2 WHERE author_person = $1 AND NOT author_automated;

-- name: RenameInHistory :exec
UPDATE card_history SET actor_name = $2 WHERE actor_person = $1 AND NOT actor_automated;

-- name: RenameInTexts :exec
-- Gives lines of the history another end, on the boards of one owner.
UPDATE card_history SET text = substr(text, 1, length(text) - length(sqlc.arg(tail)::text)) || sqlc.arg(now)::text
WHERE substr(text, 1, length(sqlc.arg(head)::text)) = sqlc.arg(head)::text AND right(text, length(sqlc.arg(tail)::text)) = sqlc.arg(tail)::text
AND card_id IN (SELECT c.id FROM cards c JOIN boards b ON b.id = c.board_id WHERE b.owner_id = sqlc.arg(owner_id));
