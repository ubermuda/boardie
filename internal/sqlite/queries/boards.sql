-- name: NextSeq :one
INSERT INTO streams (owner_id, seq) VALUES (?1, 1)
ON CONFLICT (owner_id) DO UPDATE SET seq = streams.seq + 1
RETURNING seq;

-- name: LastSeq :one
SELECT CAST(coalesce(max(seq), 0) AS integer) FROM streams WHERE owner_id = ?1;

-- name: InsertEvent :exec
INSERT INTO events (owner_id, seq, payload, created_at, seen) VALUES (?1, ?2, ?3, ?4, ?5);

-- name: EventsSince :many
SELECT payload FROM events WHERE owner_id = ?1 AND seq > ?2 ORDER BY seq LIMIT ?3;

-- name: EventsTold :many
SELECT CAST(json_remove(payload, '$.changes') AS text) AS payload FROM events
WHERE owner_id = sqlc.arg(owner_id) AND seq > sqlc.arg(after) AND seq < sqlc.arg(before) AND payload ->> 'boardId' = CAST(sqlc.arg(board) AS text) AND payload ->> 'did' IS NOT NULL
ORDER BY seq DESC LIMIT sqlc.arg(max);

-- name: EventsUnseen :many
SELECT CAST(json_remove(payload, '$.changes') AS text) AS payload FROM events
WHERE owner_id = sqlc.arg(owner_id) AND NOT seen AND payload ->> 'boardId' = CAST(sqlc.arg(board) AS text)
ORDER BY seq DESC LIMIT sqlc.arg(max);

-- name: SeeEvents :execrows
UPDATE events SET seen = 1
WHERE owner_id = sqlc.arg(owner_id) AND NOT seen AND seq > sqlc.arg(after) AND seq <= sqlc.arg(through) AND payload ->> 'boardId' = CAST(sqlc.arg(board) AS text);

-- name: PruneEvents :exec
DELETE FROM events WHERE created_at < ?1;

-- name: Boards :many
SELECT b.id, b.code, b.name, b.color, b.created_at,
       CAST((SELECT json_group_array(n.cards) FROM (
                SELECT (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL) AS cards
                FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL ORDER BY l.position) n) AS text) AS cards_per_list
FROM boards b
WHERE b.owner_id = ?1 AND b.archived_at IS NULL
ORDER BY b.created_at, b.id;

-- name: Board :one
SELECT id, code, name, color, created_at, archived_at FROM boards WHERE owner_id = ?1 AND id = ?2;

-- name: BoardByCode :one
SELECT board_id FROM board_codes WHERE owner_id = ?1 AND code = ?2;

-- name: Codes :many
SELECT code FROM board_codes WHERE owner_id = ?1;

-- name: ClaimCode :one
INSERT INTO board_codes (owner_id, code, board_id) VALUES (?1, ?2, ?3)
ON CONFLICT (owner_id, code) DO UPDATE SET board_id = board_codes.board_id
RETURNING board_id;

-- name: InsertBoard :exec
INSERT INTO boards (id, owner_id, code, name, color, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6);

-- name: UpdateBoard :exec
UPDATE boards SET code = ?2, name = ?3, color = ?4, archived_at = ?5 WHERE id = ?1;

-- name: DeleteBoard :exec
DELETE FROM boards WHERE id = ?1;

-- name: Lists :many
SELECT * FROM lists WHERE board_id = ?1 AND archived_at IS NULL ORDER BY position, id;

-- name: List :one
SELECT l.* FROM lists l JOIN boards b ON b.id = l.board_id WHERE b.owner_id = ?1 AND l.id = ?2;

-- name: InsertList :exec
INSERT INTO lists (id, board_id, name, color, card_limit, collapsed, position) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);

-- name: UpdateList :exec
UPDATE lists SET name = ?2, color = ?3, card_limit = ?4, collapsed = ?5, position = ?6, archived_at = ?7 WHERE id = ?1;

-- name: DeleteList :exec
DELETE FROM lists WHERE id = ?1;

-- name: Cards :many
SELECT c.id, CAST(b.code || '-' || c.number AS text) AS code, c.board_id, c.list_id, c.title, CAST(c.description <> '' AS boolean) AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.archived_at
FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
WHERE c.board_id = ?1 AND c.archived_at IS NULL AND l.archived_at IS NULL
ORDER BY c.position, c.id;

-- name: Card :one
SELECT c.id, CAST(b.code || '-' || c.number AS text) AS code, c.board_id, c.list_id, c.title, CAST(c.description <> '' AS boolean) AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.archived_at
FROM cards c JOIN boards b ON b.id = c.board_id
WHERE b.owner_id = ?1 AND c.id = ?2;

-- name: FindCards :many
-- Every word has to be somewhere on the card. Those with all of them in the title come first.
SELECT c.id, CAST(b.code || '-' || c.number AS text) AS code, c.board_id, c.list_id, c.title, CAST(c.description <> '' AS boolean) AS has_description, c.position,
       c.items_done, c.items_total, c.comment_count, c.attachment_count, c.created_at, c.archived_at, l.name AS list_name, b.name AS board_name
FROM cards c JOIN lists l ON l.id = c.list_id JOIN boards b ON b.id = c.board_id
WHERE b.owner_id = sqlc.arg(owner_id) AND (sqlc.narg(board) IS NULL OR c.board_id = sqlc.narg(board))
  AND c.archived_at IS NULL AND l.archived_at IS NULL AND b.archived_at IS NULL
  AND NOT EXISTS (SELECT 1 FROM json_each(CAST(sqlc.arg(words) AS text)) w
    WHERE instr(fold(c.title), w.value) = 0 AND instr(fold(c.description), w.value) = 0
      AND NOT EXISTS (SELECT 1 FROM comments m WHERE m.card_id = c.id AND instr(fold(m.text), w.value) > 0)
      AND NOT EXISTS (SELECT 1 FROM checklist_items i WHERE i.card_id = c.id AND instr(fold(i.text), w.value) > 0))
ORDER BY EXISTS (SELECT 1 FROM json_each(CAST(sqlc.arg(words) AS text)) w WHERE instr(fold(c.title), w.value) = 0), c.created_at DESC, c.id
LIMIT sqlc.arg(max);

-- name: Descriptions :many
SELECT id, description FROM cards WHERE list_id = ?1 AND archived_at IS NULL AND description <> '';

-- name: ListComments :many
SELECT m.* FROM comments m JOIN cards c ON c.id = m.card_id
WHERE c.list_id = ?1 AND c.archived_at IS NULL ORDER BY m.created_at, m.id;

-- name: DescriptionsSize :one
SELECT CAST(coalesce(sum(length(CAST(description AS BLOB))), 0) AS INTEGER) FROM cards WHERE list_id = ?1 AND archived_at IS NULL AND description <> '';

-- name: ListCommentsSize :one
SELECT CAST(coalesce(sum(length(CAST(m.text AS BLOB))), 0) AS INTEGER) FROM comments m JOIN cards c ON c.id = m.card_id
WHERE c.list_id = ?1 AND c.archived_at IS NULL;

-- name: CommentsSize :one
SELECT CAST(coalesce(sum(length(CAST(text AS BLOB))), 0) AS INTEGER) FROM comments WHERE card_id = ?1;

-- name: CardByCode :one
SELECT c.id FROM board_codes k JOIN cards c ON c.board_id = k.board_id
WHERE k.owner_id = ?1 AND k.code = ?2 AND c.number = ?3;

-- name: NextCardNumber :one
UPDATE boards SET last_card = last_card + 1 WHERE id = ?1 RETURNING code, last_card;

-- name: InsertCard :exec
INSERT INTO cards (id, board_id, list_id, title, description, position, created_at, number) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8);

-- name: UpdateCard :exec
UPDATE cards SET list_id = ?2, title = ?3, position = ?4, items_done = ?5, items_total = ?6,
       comment_count = ?7, attachment_count = ?8, archived_at = ?9
WHERE id = ?1;

-- name: DeleteCard :exec
DELETE FROM cards WHERE id = ?1;

-- name: Description :one
SELECT description FROM cards WHERE id = ?1;

-- name: SetDescription :exec
UPDATE cards SET description = ?2 WHERE id = ?1;

-- name: CardPositionAfter :one
SELECT CAST(coalesce(min(position), '') AS text) FROM cards
WHERE list_id = sqlc.arg(list_id) AND position > CAST(sqlc.arg(pos) AS text) AND id <> sqlc.arg(id) AND archived_at IS NULL;

-- name: LastCardPosition :one
SELECT CAST(coalesce(max(position), '') AS text) FROM cards WHERE list_id = ?1 AND id <> ?2 AND archived_at IS NULL;

-- name: ExistingCards :many
SELECT id FROM cards WHERE id IN (sqlc.slice(ids));

-- name: Checklists :many
SELECT * FROM checklists WHERE card_id = ?1 ORDER BY position, id;

-- name: Checklist :one
SELECT k.* FROM checklists k JOIN cards c ON c.id = k.card_id JOIN boards b ON b.id = c.board_id
WHERE b.owner_id = ?1 AND k.id = ?2;

-- name: InsertChecklist :exec
INSERT INTO checklists (id, card_id, name, position) VALUES (?1, ?2, ?3, ?4);

-- name: UpdateChecklist :exec
UPDATE checklists SET name = ?2 WHERE id = ?1;

-- name: DeleteChecklist :exec
DELETE FROM checklists WHERE id = ?1;

-- name: Items :many
SELECT * FROM checklist_items WHERE card_id = ?1 ORDER BY position, id;

-- name: Item :one
SELECT i.* FROM checklist_items i JOIN cards c ON c.id = i.card_id JOIN boards b ON b.id = c.board_id
WHERE b.owner_id = ?1 AND i.id = ?2;

-- name: InsertItem :exec
INSERT INTO checklist_items (id, checklist_id, card_id, text, done, position) VALUES (?1, ?2, ?3, ?4, ?5, ?6);

-- name: UpdateItem :exec
UPDATE checklist_items SET text = ?2, done = ?3 WHERE id = ?1;

-- name: DeleteItem :exec
DELETE FROM checklist_items WHERE id = ?1;

-- name: Comments :many
SELECT * FROM comments WHERE card_id = ?1 ORDER BY created_at, id;

-- name: Comment :one
SELECT m.* FROM comments m JOIN cards c ON c.id = m.card_id JOIN boards b ON b.id = c.board_id
WHERE b.owner_id = ?1 AND m.id = ?2;

-- name: InsertComment :exec
INSERT INTO comments (id, card_id, author_name, author_automated, author_agent, author_color, author_icon, text, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9);

-- name: UpdateComment :exec
UPDATE comments SET text = ?2, edited_at = ?3 WHERE id = ?1;

-- name: DeleteComment :exec
DELETE FROM comments WHERE id = ?1;

-- name: History :many
SELECT id, card_id, actor_name, actor_automated, text, at, CAST(previous_description IS NOT NULL AS boolean) AS has_previous
FROM card_history
WHERE card_id = sqlc.arg(card_id) AND (sqlc.narg(before) IS NULL OR id < sqlc.narg(before))
ORDER BY id DESC LIMIT sqlc.arg(max);

-- name: InsertHistory :exec
INSERT INTO card_history (id, card_id, actor_name, actor_automated, text, at, previous_description) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);

-- name: ForgetDescriptions :exec
UPDATE card_history SET previous_description = NULL
WHERE card_history.card_id = sqlc.arg(card_id) AND previous_description IS NOT NULL AND id <= (
    SELECT h.id FROM card_history h WHERE h.card_id = sqlc.arg(card_id) AND h.previous_description IS NOT NULL
    ORDER BY h.id DESC LIMIT 1 OFFSET sqlc.arg(keep)
);

-- name: PreviousDescription :one
SELECT h.card_id, h.previous_description
FROM card_history h JOIN cards c ON c.id = h.card_id JOIN boards b ON b.id = c.board_id
WHERE b.owner_id = ?1 AND h.id = ?2 AND h.previous_description IS NOT NULL;

-- name: Archived :many
SELECT CAST('card' AS text) AS kind, c.id, CAST(b.code || '-' || c.number AS text) AS code, c.title AS name, b.id AS board_id, b.name AS board_name, l.name AS list_name,
       CAST(0 AS integer) AS count, CAST(0 AS integer) AS earlier, CAST('[]' AS text) AS earlier_names, c.archived_at
FROM cards c JOIN boards b ON b.id = c.board_id JOIN lists l ON l.id = c.list_id
WHERE b.owner_id = sqlc.arg(owner_id) AND c.archived_at < sqlc.arg(before) AND (CAST(sqlc.arg(only_kind) AS text) = '' OR CAST(sqlc.arg(only_kind) AS text) = 'card')
UNION ALL
SELECT 'list', l.id, '', l.name, b.id, b.name, '',
       (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NULL),
       (SELECT count(*) FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL),
       (SELECT json_group_array(n.title) FROM (
                SELECT c.title FROM cards c WHERE c.list_id = l.id AND c.archived_at IS NOT NULL ORDER BY c.archived_at DESC, c.id LIMIT 3) n), l.archived_at
FROM lists l JOIN boards b ON b.id = l.board_id
WHERE b.owner_id = sqlc.arg(owner_id) AND l.archived_at < sqlc.arg(before) AND (CAST(sqlc.arg(only_kind) AS text) = '' OR CAST(sqlc.arg(only_kind) AS text) = 'list')
UNION ALL
SELECT 'board', b.id, b.code, b.name, b.id, b.name, '',
       (SELECT count(*) FROM lists l WHERE l.board_id = b.id AND l.archived_at IS NULL), 0, '[]', b.archived_at
FROM boards b
WHERE b.owner_id = sqlc.arg(owner_id) AND b.archived_at < sqlc.arg(before) AND (CAST(sqlc.arg(only_kind) AS text) = '' OR CAST(sqlc.arg(only_kind) AS text) = 'board')
ORDER BY archived_at DESC LIMIT sqlc.arg(max);
