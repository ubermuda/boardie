-- +goose Up
-- Which install this is. New files are kept under this ID, and only those are ever
-- cleaned up. It isn't copied to another database, which has its own.
CREATE TABLE install (
    only_one boolean PRIMARY KEY NOT NULL DEFAULT 1 CHECK (only_one),
    id       uuid_text NOT NULL
);
INSERT INTO install (id)
SELECT substr(h, 1, 8) || '-' || substr(h, 9, 4) || '-4' || substr(h, 14, 3) || '-a' || substr(h, 18, 3) || '-' || substr(h, 21)
FROM (SELECT lower(hex(randomblob(16))) AS h);

-- +goose Down
DROP TABLE install;
