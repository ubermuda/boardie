-- name: Attachments :many
SELECT * FROM attachments WHERE card_id = ?1 ORDER BY created_at, id;

-- name: Attachment :one
SELECT * FROM attachments WHERE id = ?1;

-- name: InsertAttachment :exec
INSERT INTO attachments (id, card_id, name, size, type, has_preview, file_key, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8);

-- name: DeleteAttachment :execrows
DELETE FROM attachments WHERE id = ?1;

-- name: CardsWithAttachments :many
SELECT DISTINCT card_id FROM attachments WHERE card_id > sqlc.arg(after) ORDER BY card_id LIMIT 500;

-- name: DeleteCardAttachments :exec
DELETE FROM attachments WHERE card_id = ?1;

-- name: UsedFileKeys :many
SELECT file_key FROM attachments WHERE file_key IN (sqlc.slice(keys));

-- name: InstallID :one
SELECT id FROM install;

-- name: FilesSize :one
-- One file counts for more than its size, and its preview for a fixed amount.
SELECT CAST(coalesce(sum(a.size + CAST(sqlc.arg(file) AS integer) + CASE WHEN a.has_preview THEN CAST(sqlc.arg(preview) AS integer) ELSE 0 END), 0) AS integer) AS size
FROM attachments a JOIN cards c ON c.id = a.card_id JOIN boards b ON b.id = c.board_id WHERE b.owner_id = ?1;

-- name: CardsGone :many
-- Some cards that no longer exist, but still have files with such a key.
SELECT DISTINCT a.card_id FROM attachments a WHERE a.file_key > sqlc.arg(first) AND a.file_key < sqlc.arg(last)
AND NOT EXISTS (SELECT 1 FROM cards c WHERE c.id = a.card_id) LIMIT 500;
