// Package database picks the database that keeps everything: PostgreSQL, or a
// SQLite file.
package database

import (
	"context"
	"database/sql"
	"strings"
	"time"

	"github.com/alexedwards/scs/v2"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
	"github.com/ubermuda/boardie/internal/oauth"
	"github.com/ubermuda/boardie/internal/postgres"
	"github.com/ubermuda/boardie/internal/sqlite"
	"github.com/ubermuda/boardie/internal/updates"
)

// DB is everything the server needs from a database.
type DB interface {
	core.Transactor
	core.Journal
	core.Feed
	boards.Store
	access.Store
	attachments.Store
	limits.Store
	beta.Store
	oauth.Store
	updates.Store
	Sessions() scs.CtxStore

	Prune(ctx context.Context, olderThan time.Time) error
	PruneSessions(ctx context.Context) error
	PruneOAuth(ctx context.Context) error

	// Dump reads everything as it is at one moment, and Load can replace it.
	Dump(ctx context.Context) (*sql.Tx, error)
	Load(ctx context.Context) (*sql.Tx, error)

	Ping(ctx context.Context) error
	Size(ctx context.Context) (int64, error)
	Close()
}

var (
	_ DB = (*postgres.DB)(nil)
	_ DB = (*sqlite.DB)(nil)
)

// Claim makes sure that no other server uses a SQLite database, before anything
// in it is read or brought up to date. PostgreSQL can have more than one.
func Claim(ctx context.Context, address string) (release func() error, err error) {
	if !strings.HasPrefix(address, sqlite.Scheme) {
		return func() error { return nil }, nil
	}
	// Longer than a server takes to stop.
	return sqlite.Claim(ctx, address, 20*time.Second)
}

// OpenExisting is Open for a database that has to be there already.
func OpenExisting(ctx context.Context, address string) (DB, error) {
	if strings.HasPrefix(address, sqlite.Scheme) {
		if err := sqlite.Exists(address); err != nil {
			return nil, err
		}
	}
	return Open(ctx, address)
}

// Open connects to the database at an address, and brings it up to date.
func Open(ctx context.Context, address string) (DB, error) {
	// An error can't come with d: a DB that holds a nil pointer isn't nil.
	if strings.HasPrefix(address, sqlite.Scheme) {
		d, err := sqlite.Open(ctx, address)
		if err != nil {
			return nil, err
		}
		return d, nil
	}
	d, err := postgres.Open(ctx, address)
	if err != nil {
		return nil, err
	}
	return d, nil
}
