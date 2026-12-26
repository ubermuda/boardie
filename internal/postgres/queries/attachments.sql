-- name: Attachments :many
SELECT * FROM attachments WHERE card_id = $1 ORDER BY created_at, id;

-- name: Attachment :one
SELECT * FROM attachments WHERE id = $1;

-- name: InsertAttachment :exec
INSERT INTO attachments (id, card_id, name, size, type, has_preview, file_key, created_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8);

-- name: DeleteAttachment :execrows
DELETE FROM attachments WHERE id = $1;

-- name: CardsWithAttachments :many
SELECT DISTINCT card_id FROM attachments WHERE card_id > sqlc.arg(after) ORDER BY card_id LIMIT 500;

-- name: DeleteCardAttachments :exec
DELETE FROM attachments WHERE card_id = $1;

-- name: UsedFileKeys :many
SELECT file_key FROM attachments WHERE file_key = ANY(sqlc.arg(keys)::text[]);

-- name: InstallID :one
SELECT id FROM install;
