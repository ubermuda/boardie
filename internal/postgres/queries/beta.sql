-- name: Seats :one
-- Somebody takes a seat once they can sign in, so an invite that wasn't used doesn't count.
SELECT total, (SELECT count(*) FROM people WHERE removed_at IS NULL AND (password_hash <> '' OR oidc_subject <> '')) AS taken FROM seats;

-- name: SetSeats :exec
INSERT INTO seats (total) VALUES (sqlc.arg(total)) ON CONFLICT (only_one) DO UPDATE SET total = excluded.total;

-- name: RemoveSeats :exec
DELETE FROM seats;
