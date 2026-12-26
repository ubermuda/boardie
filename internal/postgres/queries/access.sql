-- name: Account :one
SELECT * FROM account;

-- name: InsertAccount :exec
INSERT INTO account (owner_id, email, password_hash, local_sign_in, oidc_issuer, oidc_subject, created_at, hidden_is_local)
VALUES ($1, $2, $3, $4, $5, $6, $7, $8);

-- name: UpdateAccount :exec
UPDATE account SET email = $1, password_hash = $2, local_sign_in = $3, oidc_issuer = $4, oidc_subject = $5, hidden_is_local = $6;

-- name: AddResetLink :exec
INSERT INTO reset_links (hash, until) VALUES ($1, $2);

-- name: HasResetLink :one
SELECT EXISTS (SELECT 1 FROM reset_links WHERE hash = sqlc.arg(hash) AND until > sqlc.arg(now));

-- name: DeleteResetLinks :exec
DELETE FROM reset_links;

-- name: PruneResetLinks :exec
DELETE FROM reset_links WHERE until <= sqlc.arg(now);

-- name: Secret :one
INSERT INTO secrets (name, value) VALUES ($1, $2)
ON CONFLICT (name) DO UPDATE SET name = excluded.name
RETURNING value;

-- name: FindSession :one
SELECT data FROM sessions WHERE token = $1 AND expires > now();

-- name: SaveSession :exec
INSERT INTO sessions (token, data, expires) VALUES ($1, $2, $3)
ON CONFLICT (token) DO UPDATE SET data = excluded.data, expires = excluded.expires;

-- name: DeleteSession :execrows
DELETE FROM sessions WHERE token = $1;

-- name: EndSessions :execrows
DELETE FROM sessions;

-- name: PruneSessions :exec
DELETE FROM sessions WHERE expires <= now();

-- name: Agents :many
SELECT * FROM agents WHERE owner_id = $1 ORDER BY created_at, id;

-- name: Agent :one
SELECT * FROM agents WHERE id = $1;

-- name: AgentByKey :one
SELECT * FROM agents WHERE key_hash = $1;

-- name: InsertAgent :exec
INSERT INTO agents (id, owner_id, name, kind, key_hash, key_ending, created_at, color, icon, read_only) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10);

-- name: DeleteAgent :execrows
DELETE FROM agents WHERE owner_id = $1 AND id = $2;

-- name: TouchAgent :exec
UPDATE agents SET last_active_at = $2 WHERE id = $1;

-- name: SetAgentIcon :exec
WITH a AS (UPDATE agents SET icon = sqlc.arg(icon) WHERE agents.id = sqlc.arg(id))
UPDATE comments SET author_icon = sqlc.arg(icon) WHERE author_agent = sqlc.arg(id)::uuid;

-- name: SetAgentReadOnly :exec
UPDATE agents SET read_only = $2 WHERE id = $1;

-- name: SetAgentPaused :exec
UPDATE agents SET paused = $2 WHERE id = $1;

-- name: RenameAgent :exec
UPDATE agents SET name = $2 WHERE id = $1;
