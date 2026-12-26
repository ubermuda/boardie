-- name: OAuthClient :one
SELECT * FROM oauth_clients WHERE id = ?1;

-- name: InsertOAuthClient :exec
INSERT INTO oauth_clients (id, metadata, created_at) VALUES (?1, ?2, ?3);

-- name: ApproveOAuthClient :exec
UPDATE oauth_clients SET approved = true WHERE id = ?1;

-- name: OAuthDocument :one
SELECT record FROM oauth_documents WHERE id = ?1;

-- name: SaveOAuthDocument :exec
INSERT INTO oauth_documents (id, domain, record, expires_at) VALUES (?1, ?2, ?3, ?4)
ON CONFLICT (id) DO UPDATE SET domain = excluded.domain, record = excluded.record, expires_at = excluded.expires_at;

-- name: DeleteOAuthDocument :exec
DELETE FROM oauth_documents WHERE id = ?1;

-- name: PruneOAuthDocuments :exec
DELETE FROM oauth_documents WHERE expires_at < ?1;

-- name: CountOAuthDocuments :one
SELECT count(*) FROM oauth_documents WHERE domain = ?1;

-- name: InsertOAuthRequest :exec
INSERT INTO oauth_requests (id, query, expires_at) VALUES (?1, ?2, ?3);

-- name: OAuthRequest :one
SELECT query FROM oauth_requests WHERE id = sqlc.arg(id) AND expires_at > sqlc.arg(now);

-- name: DeleteOAuthRequest :execrows
DELETE FROM oauth_requests WHERE id = sqlc.arg(id) AND expires_at > sqlc.arg(now);

-- name: InsertOAuthGrant :exec
INSERT INTO oauth_grants (kind, signature, request_id, client_id, agent_id, data, expires_at)
VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);

-- name: OAuthGrant :one
SELECT * FROM oauth_grants WHERE kind = ?1 AND signature = ?2;

-- name: UpdateOAuthGrant :execrows
UPDATE oauth_grants SET data = ?3 WHERE kind = ?1 AND signature = ?2;

-- name: DeleteOAuthGrant :execrows
DELETE FROM oauth_grants WHERE kind = ?1 AND signature = ?2;

-- name: UseOAuthGrant :execrows
-- Works for one caller only, however many ask at the same time.
UPDATE oauth_grants SET active = false WHERE kind = ?1 AND signature = ?2 AND active;

-- name: EndOAuthGrants :exec
UPDATE oauth_grants SET active = false WHERE kind = ?1 AND request_id = ?2;

-- name: DeleteOAuthGrants :execrows
DELETE FROM oauth_grants WHERE kind = ?1 AND request_id = ?2;

-- name: UseOAuthChallenge :execrows
INSERT INTO oauth_challenges (client_id, challenge, expires_at) VALUES (sqlc.arg(client_id), sqlc.arg(challenge), sqlc.arg(expires_at))
ON CONFLICT (client_id, challenge) DO UPDATE SET expires_at = excluded.expires_at WHERE oauth_challenges.expires_at < sqlc.arg(now);

-- name: PruneOAuthGrants :exec
DELETE FROM oauth_grants WHERE expires_at < sqlc.arg(now);

-- name: PruneOAuthRequests :exec
-- Only the newest are kept.
DELETE FROM oauth_requests WHERE oauth_requests.expires_at < sqlc.arg(now)
    OR id NOT IN (SELECT r.id FROM oauth_requests r ORDER BY r.expires_at DESC LIMIT 1000);

-- name: PruneOAuthChallenges :exec
DELETE FROM oauth_challenges WHERE expires_at < sqlc.arg(now);

-- name: PruneOAuthClients :exec
-- Anyone can register, so those never approved don't stay forever.
DELETE FROM oauth_clients WHERE NOT approved AND (
    oauth_clients.created_at < sqlc.arg(old)
    OR id NOT IN (SELECT c.id FROM oauth_clients c WHERE NOT c.approved ORDER BY c.created_at DESC LIMIT 1000));

-- name: EndOAuthClient :exec
UPDATE oauth_grants SET active = false WHERE kind = 'refresh' AND client_id = ?1;
