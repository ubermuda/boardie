package postgres

import (
	"context"
	"reflect"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/postgres/db"
)

// checked refuses text that PostgreSQL can't keep: a zero byte, or bytes that aren't UTF-8.
// The database would refuse it too, but that looks like a problem of the server.
type checked struct{ db.DBTX }

func (c checked) Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error) {
	if err := check(args); err != nil {
		return pgconn.CommandTag{}, err
	}
	return c.DBTX.Exec(ctx, sql, args...)
}

func (c checked) Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error) {
	if err := check(args); err != nil {
		return nil, err
	}
	return c.DBTX.Query(ctx, sql, args...)
}

func (c checked) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	if err := check(args); err != nil {
		return refused{err}
	}
	return c.DBTX.QueryRow(ctx, sql, args...)
}

type refused struct{ err error }

func (r refused) Scan(...any) error { return r.err }

func check(args []any) error {
	for _, a := range args {
		// IDs and other types of text have the same kind as text.
		v := reflect.ValueOf(a)
		if v.Kind() == reflect.Pointer {
			v = v.Elem()
		}
		if v.Kind() != reflect.String {
			continue
		}
		if s := v.String(); strings.IndexByte(s, 0) >= 0 || !utf8.ValidString(s) {
			return core.Invalid("That contains characters that can’t be saved.")
		}
	}
	return nil
}
