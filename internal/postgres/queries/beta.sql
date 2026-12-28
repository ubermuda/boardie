-- name: Seats :one
-- Somebody takes a seat once they can sign in, so an invite that wasn't used doesn't count.
SELECT total, (SELECT count(*) FROM people WHERE removed_at IS NULL AND (password_hash <> '' OR oidc_subject <> '')) AS taken FROM seats;

-- name: SetSeats :exec
INSERT INTO seats (total) VALUES (sqlc.arg(total)) ON CONFLICT (only_one) DO UPDATE SET total = excluded.total;

-- name: RemoveSeats :exec
DELETE FROM seats;

-- name: Waiting :many
SELECT * FROM waiting ORDER BY at, id;

-- name: WaitingByEmail :one
SELECT * FROM waiting WHERE lower(email) = lower($1);

-- name: AddWaiting :exec
INSERT INTO waiting (id, email, at) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING;

-- name: RemoveWaiting :exec
DELETE FROM waiting WHERE id = $1;

-- name: RemoveOldWaiting :exec
DELETE FROM waiting WHERE at < $1;

-- name: InvitedTeams :many
-- The owners of teams that nobody came into yet.
SELECT * FROM people WHERE id = owner_id AND removed_at IS NULL AND last_active_at IS NULL AND password_hash = '' AND oidc_subject = '' AND invite_hash IS NOT NULL ORDER BY created_at, id;
