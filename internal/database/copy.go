package database

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
)

// tables is everything there is to copy. A table comes after the ones it
// refers to. Only install stays behind: the copy is an install of its own, so that the
// two never clean up each other's files.
var tables = []string{
	"account", "people", "pictures", "reset_links", "browsers", "secrets", "sessions", "agents", "paused_teams",
	"boards", "board_codes", "board_people", "lists", "cards", "checklists", "checklist_items", "links", "comments", "card_history", "attachments",
	"streams", "events", "event_things", "unseen",
	"oauth_clients", "oauth_documents", "oauth_requests", "oauth_challenges", "oauth_grants",
	"updates", "seats", "accepted_terms", "waiting",
}

// Copy puts everything from one database in another one that has no boards and
// no account yet. It copies all or nothing. The files of attachments aren't in
// the database, so they stay where they are.
func Copy(ctx context.Context, from, to DB) (rows int, err error) {
	src, err := from.Dump(ctx)
	if err != nil {
		return 0, err
	}
	defer src.Rollback()
	dst, err := to.Load(ctx)
	if err != nil {
		return 0, err
	}
	defer dst.Rollback()
	var used bool
	if err := dst.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM boards) OR EXISTS (SELECT 1 FROM account)").Scan(&used); err != nil {
		return 0, err
	}
	if used {
		return 0, errors.New("the database to copy to already has boards or an account, so nothing was copied")
	}
	// A server that ran on it for a moment leaves keys and settings behind.
	for i := len(tables) - 1; i >= 0; i-- {
		if _, err := dst.ExecContext(ctx, "DELETE FROM "+tables[i]); err != nil {
			return 0, err
		}
	}
	for _, t := range tables {
		n, err := copyTable(ctx, src, dst, t)
		if err != nil {
			return 0, fmt.Errorf("copying %s: %w", t, err)
		}
		rows += n
	}
	return rows, dst.Commit()
}

func copyTable(ctx context.Context, src, dst *sql.Tx, table string) (int, error) {
	in, err := src.QueryContext(ctx, "SELECT * FROM "+table)
	if err != nil {
		return 0, err
	}
	defer in.Close()
	columns, err := in.Columns()
	if err != nil {
		return 0, err
	}
	// The order of the columns can differ, and so can how each one is stored.
	list := strings.Join(columns, ", ")
	types, err := columnTypes(ctx, dst, table, list)
	if err != nil {
		return 0, err
	}
	marks := make([]string, len(columns))
	values, targets := make([]any, len(columns)), make([]any, len(columns))
	for i := range columns {
		marks[i], targets[i] = fmt.Sprintf("$%d", i+1), &values[i]
	}
	insert, err := dst.PrepareContext(ctx, fmt.Sprintf("INSERT INTO %s (%s) VALUES (%s)", table, list, strings.Join(marks, ", ")))
	if err != nil {
		return 0, err
	}
	defer insert.Close()
	n := 0
	for in.Next() {
		if err := in.Scan(targets...); err != nil {
			return n, err
		}
		for i, v := range values {
			values[i] = as(types[i], v)
		}
		if _, err := insert.ExecContext(ctx, values...); err != nil {
			return n, err
		}
		n++
	}
	return n, in.Err()
}

// as turns a value into the kind its new column wants. SQLite has no booleans
// of its own, and keeps JSON as bytes.
func as(columnType string, v any) any {
	switch v := v.(type) {
	case int64:
		if columnType == "BOOL" {
			return v != 0
		}
	case string:
		if columnType == "BYTEA" || columnType == "BLOB" {
			return []byte(v)
		}
	case []byte:
		if columnType != "BYTEA" && columnType != "BLOB" {
			return string(v)
		}
	}
	return v
}

func columnTypes(ctx context.Context, tx *sql.Tx, table, list string) ([]string, error) {
	rows, err := tx.QueryContext(ctx, fmt.Sprintf("SELECT %s FROM %s LIMIT 0", list, table))
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	types, err := rows.ColumnTypes()
	if err != nil {
		return nil, err
	}
	out := make([]string, len(types))
	for i, t := range types {
		out[i] = strings.ToUpper(t.DatabaseTypeName())
	}
	return out, rows.Err()
}
