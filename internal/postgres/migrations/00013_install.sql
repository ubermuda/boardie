-- +goose Up
-- Which install this is. New files are kept under this ID, and only those are ever
-- cleaned up. It isn't copied to another database, which has its own.
CREATE TABLE install (
    only_one boolean PRIMARY KEY DEFAULT true CHECK (only_one),
    id       uuid    NOT NULL
);
INSERT INTO install (id) VALUES (gen_random_uuid());

-- +goose Down
DROP TABLE install;
