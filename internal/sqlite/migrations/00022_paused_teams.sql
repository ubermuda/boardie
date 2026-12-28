-- +goose Up
-- Teams that can't use their boards until they are resumed. The team can be without its owner.
CREATE TABLE paused_teams (
    owner_id  uuid_text PRIMARY KEY NOT NULL,
    -- For the people on the team.
    message   text NOT NULL,
    paused_at timestamp NOT NULL
);

-- +goose Down
DROP TABLE paused_teams;
