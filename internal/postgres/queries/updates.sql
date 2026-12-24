-- name: Updates :one
SELECT * FROM updates;

-- name: SaveUpdates :exec
UPDATE updates SET daily = $1, checked_at = $2, latest = $3, dismissed = $4;
