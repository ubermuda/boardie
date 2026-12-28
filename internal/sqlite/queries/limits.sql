-- name: TextSize :one
-- The length is stored with a text, so the texts themselves aren't read.
SELECT CAST(sum(s.n) AS integer) AS size FROM (
    SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(b.name)), 0) AS n FROM boards b WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(k.code)), 0) AS n FROM board_codes k WHERE k.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(l.name)), 0) AS n FROM lists l JOIN boards b ON b.id = l.board_id WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(c.title) + octet_length(c.description)), 0) AS n FROM cards c JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(k.name)), 0) AS n FROM checklists k JOIN cards c ON c.id = k.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(k.url) + octet_length(k.name)), 0) AS n FROM links k JOIN cards c ON c.id = k.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(i.text)), 0) AS n FROM checklist_items i JOIN cards c ON c.id = i.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(m.text)), 0) AS n FROM comments m JOIN cards c ON c.id = m.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(h.text) + coalesce(octet_length(h.previous_description), 0)), 0) AS n FROM card_history h JOIN cards c ON c.id = h.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(p.name)), 0) AS n FROM people p WHERE p.owner_id = ?1
    UNION ALL SELECT count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(g.name)), 0) AS n FROM agents g JOIN people p ON p.id = g.person_id WHERE p.owner_id = ?1
) s;

-- name: EventsSize :one
SELECT CAST(count(*) * CAST(sqlc.arg(row) AS integer) + coalesce(sum(octet_length(payload)), 0) AS integer) AS size FROM events WHERE owner_id = ?1;

-- name: TrimEvents :exec
-- Keeps the newest that fit, and always the last one.
DELETE FROM events WHERE events.owner_id = ?1 AND events.seq <= (
    SELECT max(e.seq) FROM (
        SELECT seq, sum(octet_length(payload) + CAST(sqlc.arg(row) AS integer)) OVER (ORDER BY seq DESC) AS size FROM events WHERE owner_id = ?1
    ) e WHERE e.size > CAST(sqlc.arg(keep) AS integer)
) AND events.seq < (SELECT s.seq FROM streams s WHERE s.owner_id = ?1);
