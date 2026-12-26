-- +goose Up
-- Gray is no longer a color for boards, and yellow took its place.
UPDATE boards SET color = 'yellow' WHERE color = 'graphite';

-- +goose Down
UPDATE boards SET color = 'graphite' WHERE color = 'yellow';
UPDATE boards SET color = 'blue' WHERE color IN ('teal', 'lime', 'rose');
