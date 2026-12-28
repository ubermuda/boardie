-- name: Account :one
SELECT * FROM account;

-- name: InsertAccount :exec
INSERT INTO account (owner_id, local_sign_in, hidden_is_local, created_at) VALUES ($1, $2, $3, $4);

-- name: UpdateAccount :exec
UPDATE account SET local_sign_in = $1, hidden_is_local = $2;

-- name: HasTeams :one
-- Whether somebody belongs to another owner than the account's.
SELECT EXISTS (SELECT 1 FROM people WHERE owner_id NOT IN (SELECT a.owner_id FROM account a));

-- name: People :many
SELECT * FROM people WHERE owner_id = $1 AND removed_at IS NULL ORDER BY created_at, id;

-- name: Person :one
SELECT * FROM people WHERE id = $1 AND removed_at IS NULL;

-- name: PersonOf :one
-- Only when they belong to this owner.
SELECT * FROM people WHERE id = $1 AND owner_id = $2 AND removed_at IS NULL;

-- name: PersonByEmail :one
SELECT * FROM people WHERE lower(email) = lower($1) AND email <> '' AND removed_at IS NULL;

-- name: PersonByOIDC :one
SELECT * FROM people WHERE oidc_issuer = $1 AND oidc_subject = $2 AND oidc_subject <> '' AND removed_at IS NULL;

-- name: PersonByInvite :one
SELECT * FROM people WHERE invite_hash = $1 AND removed_at IS NULL;

-- name: InsertPerson :exec
INSERT INTO people (id, owner_id, name, named, color, email, password_hash, oidc_issuer, oidc_subject, invite_hash, invite_until, created_at, invited_by, invite_email)
VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14);

-- name: UpdatePerson :exec
UPDATE people SET name = $2, named = $3, color = $4, picture = $5, email = $6, password_hash = $7, oidc_issuer = $8, oidc_subject = $9, quiet = $10 WHERE id = $1;

-- name: SetInvite :exec
UPDATE people SET invite_hash = $2, invite_until = $3, invite_email = $4 WHERE id = $1;

-- name: EndSessions :exec
UPDATE people SET round = round + 1 WHERE id = $1;

-- name: TouchPerson :exec
UPDATE people SET last_active_at = $2 WHERE id = $1;

-- name: RemovePerson :exec
UPDATE people SET removed_at = $2, round = round + 1, picture = '', last_active_at = NULL, email = '', password_hash = '', oidc_issuer = '', oidc_subject = '', invite_hash = NULL, invite_until = NULL, invite_email = '' WHERE id = $1;

-- name: Picture :one
SELECT data FROM pictures WHERE person_id = $1 AND EXISTS (SELECT 1 FROM people p WHERE p.id = person_id AND p.owner_id = $2);

-- name: SetPicture :exec
INSERT INTO pictures (person_id, data) VALUES ($1, $2) ON CONFLICT (person_id) DO UPDATE SET data = excluded.data;

-- name: DeletePicture :exec
DELETE FROM pictures WHERE person_id = $1;

-- name: AddResetLink :exec
INSERT INTO reset_links (hash, person_id, until) VALUES ($1, $2, $3);

-- name: ResetLink :one
SELECT person_id FROM reset_links WHERE hash = sqlc.arg(hash) AND until > sqlc.arg(now);

-- name: DeleteResetLinks :exec
DELETE FROM reset_links WHERE person_id = $1;

-- name: PruneResetLinks :exec
DELETE FROM reset_links WHERE until <= sqlc.arg(now);

-- name: Browsers :many
SELECT * FROM browsers WHERE at > sqlc.arg(since) ORDER BY at, id;

-- name: SaveBrowser :exec
INSERT INTO browsers (id, browser, person_id, name, state, at) VALUES ($1, $2, $3, $4, $5, $6)
ON CONFLICT (browser, person_id) DO UPDATE SET name = excluded.name, state = excluded.state, at = excluded.at;

-- name: DeleteBrowsers :exec
DELETE FROM browsers WHERE person_id = $1;

-- name: PruneBrowsers :exec
DELETE FROM browsers WHERE at <= sqlc.arg(until);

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

-- name: PruneSessions :exec
DELETE FROM sessions WHERE expires <= now();

-- name: Agents :many
SELECT * FROM agents WHERE person_id = $1 ORDER BY created_at, id;

-- name: Agent :one
SELECT sqlc.embed(agents), sqlc.embed(people) FROM agents JOIN people ON people.id = agents.person_id WHERE agents.id = $1;

-- name: AgentByKey :one
SELECT sqlc.embed(agents), sqlc.embed(people) FROM agents JOIN people ON people.id = agents.person_id WHERE agents.key_hash = $1;

-- name: InsertAgent :exec
INSERT INTO agents (id, person_id, name, kind, key_hash, key_ending, created_at, color, icon, read_only, picked) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11);

-- name: DeleteAgent :execrows
DELETE FROM agents WHERE person_id = $1 AND id = $2;

-- name: DeleteAgents :exec
DELETE FROM agents WHERE person_id = $1;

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

-- name: RenameRemoved :exec
UPDATE people SET name = $2 WHERE id = $1;

-- name: DeleteTeamBoards :exec
DELETE FROM boards WHERE owner_id = $1;

-- name: DeleteTeamEvents :exec
DELETE FROM events WHERE owner_id = $1;

-- name: DeleteTeamStream :exec
DELETE FROM streams WHERE owner_id = $1;

-- name: DeleteTeamAgents :exec
DELETE FROM agents WHERE person_id IN (SELECT p.id FROM people p WHERE p.owner_id = $1);

-- name: DeleteTeamPeople :exec
-- Also those who were removed. Their pictures, links, and browsers go with them.
DELETE FROM people WHERE owner_id = $1;

-- name: DeleteInvited :execrows
-- Only for the owner of a team that nobody came into yet, so there is nothing else to delete.
DELETE FROM people WHERE id = $1 AND owner_id = $1 AND last_active_at IS NULL AND password_hash = '' AND oidc_subject = '' AND invite_hash IS NOT NULL;

-- name: DeleteOldInvited :exec
DELETE FROM people WHERE id = owner_id AND last_active_at IS NULL AND password_hash = '' AND oidc_subject = '' AND invite_until < $1;

-- name: ForgetInviteEmails :exec
UPDATE people SET invite_email = '' WHERE invite_email <> '' AND invite_until < $1;

-- name: AcceptTerms :exec
INSERT INTO accepted_terms (person_id, version, at) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING;

-- name: HasAccepted :one
SELECT EXISTS (SELECT 1 FROM accepted_terms WHERE person_id = $1 AND version = $2);

-- name: AcceptedTerms :many
SELECT * FROM accepted_terms ORDER BY at, person_id;

-- name: TermsOf :many
SELECT * FROM accepted_terms WHERE person_id = $1 ORDER BY at;

-- name: ForgetTerms :exec
DELETE FROM accepted_terms WHERE person_id = $1;

-- name: PauseTeam :exec
INSERT INTO paused_teams (owner_id, message, paused_at) VALUES (sqlc.arg(owner_id), sqlc.arg(message), sqlc.arg(paused_at))
ON CONFLICT (owner_id) DO UPDATE SET message = excluded.message, paused_at = excluded.paused_at;

-- name: ResumeTeam :exec
DELETE FROM paused_teams WHERE owner_id = sqlc.arg(owner_id);

-- name: TeamPause :one
SELECT * FROM paused_teams WHERE owner_id = sqlc.arg(owner_id);

-- name: PausedTeams :many
SELECT * FROM paused_teams;

-- name: Everybody :many
SELECT * FROM people WHERE removed_at IS NULL ORDER BY created_at, id;

-- name: EveryAgent :many
SELECT * FROM agents ORDER BY created_at, id;
