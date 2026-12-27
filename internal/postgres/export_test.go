package postgres

import (
	"context"
	"database/sql"

	"github.com/pressly/goose/v3"
)

// UpTo updates an empty database to what an older version had.
func UpTo(ctx context.Context, d *sql.DB, version int64) error {
	dir, err := subFS()
	if err != nil {
		return err
	}
	p, err := goose.NewProvider(goose.DialectPostgres, d, dir, goose.WithGoMigrations(goose.NewGoMigration(8, &goose.GoFunc{RunTx: giveCodes}, nil)))
	if err != nil {
		return err
	}
	_, err = p.UpTo(ctx, version)
	return err
}
