-- +goose Up
-- An install has one account.
CREATE TABLE account (
    only_one      boolean PRIMARY KEY DEFAULT true CHECK (only_one),
    owner_id      uuid        NOT NULL UNIQUE,
    email         text        NOT NULL,
    password_hash text        NOT NULL,
    local_sign_in text        NOT NULL,
    oidc_issuer   text        NOT NULL,
    oidc_subject  text        NOT NULL,
    reset_hash    bytea,
    reset_until   timestamptz,
    created_at    timestamptz NOT NULL
);

CREATE TABLE secrets (
    name  text PRIMARY KEY,
    value bytea NOT NULL
);

CREATE TABLE sessions (
    token   text PRIMARY KEY,
    data    bytea       NOT NULL,
    expires timestamptz NOT NULL
);
CREATE INDEX sessions_expires ON sessions (expires);

CREATE TABLE agents (
    id             uuid PRIMARY KEY,
    owner_id       uuid        NOT NULL,
    name           text        NOT NULL,
    kind           text        NOT NULL,
    key_hash       bytea UNIQUE,
    key_ending     text        NOT NULL,
    created_at     timestamptz NOT NULL,
    last_active_at timestamptz
);
CREATE INDEX agents_owner ON agents (owner_id);

-- +goose Down
DROP TABLE agents, sessions, secrets, account;
