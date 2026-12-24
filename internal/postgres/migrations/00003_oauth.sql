-- +goose Up
-- Programs that ask to connect, as they registered themselves.
CREATE TABLE oauth_clients (
    id         text PRIMARY KEY,
    metadata   jsonb       NOT NULL,
    approved   boolean     NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL
);
CREATE INDEX oauth_clients_waiting ON oauth_clients (created_at) WHERE NOT approved;

-- What programs that are known by a web address say there. A cache.
CREATE TABLE oauth_documents (
    id         text PRIMARY KEY,
    domain     text        NOT NULL,
    record     jsonb       NOT NULL,
    expires_at timestamptz NOT NULL
);
CREATE INDEX oauth_documents_domain ON oauth_documents (domain);

-- Requests waiting for the person's answer.
CREATE TABLE oauth_requests (
    id         text PRIMARY KEY,
    query      text        NOT NULL,
    expires_at timestamptz NOT NULL
);

-- Codes and tokens, by signature: the values themselves aren't kept.
-- Disconnecting an agent removes its rows, so its access ends at once.
CREATE TABLE oauth_grants (
    kind             text        NOT NULL,
    signature        text        NOT NULL,
    request_id       text        NOT NULL,
    client_id        text        NOT NULL,
    agent_id         uuid        NOT NULL REFERENCES agents (id) ON DELETE CASCADE,
    data             jsonb       NOT NULL,
    active           boolean     NOT NULL DEFAULT true,
    expires_at       timestamptz NOT NULL,
    PRIMARY KEY (kind, signature)
);
CREATE INDEX oauth_grants_request ON oauth_grants (request_id);
CREATE INDEX oauth_grants_agent ON oauth_grants (agent_id);
CREATE INDEX oauth_grants_expires ON oauth_grants (expires_at);

CREATE TABLE oauth_challenges (
    client_id  text        NOT NULL,
    challenge  text        NOT NULL,
    expires_at timestamptz NOT NULL,
    PRIMARY KEY (client_id, challenge)
);

-- +goose Down
DROP TABLE oauth_challenges, oauth_grants, oauth_requests, oauth_documents, oauth_clients;
