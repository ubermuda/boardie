-- +goose Up
-- Who has a card: a person, or an agent or script. Never both.
ALTER TABLE cards ADD COLUMN assignee_person uuid REFERENCES people (id) ON DELETE SET NULL;
ALTER TABLE cards ADD COLUMN assignee_agent uuid REFERENCES agents (id) ON DELETE SET NULL;

-- +goose Down
ALTER TABLE cards DROP COLUMN assignee_agent;
ALTER TABLE cards DROP COLUMN assignee_person;
