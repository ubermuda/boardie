-- name: Seats :one
-- Whoever can sign in has a seat, and whoever has a link that works.
SELECT total,
    (SELECT count(*) FROM people p WHERE p.removed_at IS NULL AND (p.password_hash <> '' OR p.oidc_subject <> '')) AS joined,
    (SELECT count(*) FROM people p WHERE p.removed_at IS NULL AND p.password_hash = '' AND p.oidc_subject = '' AND p.invite_until > sqlc.arg(now)) AS invited
FROM seats;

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
