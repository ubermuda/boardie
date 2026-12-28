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
