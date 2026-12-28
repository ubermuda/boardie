// Package postgres is the PostgreSQL side of the data layer. It implements the
// store, transaction and event interfaces the modules define. The sqlite
// package does the same, and both pass the tests in internal/storetest.
package postgres

import (
	"context"
	"database/sql"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"
	"github.com/pressly/goose/v3/lock"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/postgres/db"
)

//go:embed migrations/*.sql
var migrations embed.FS

type DB struct {
	pool *pgxpool.Pool
	// Changes wait here for their turn, not in the database, where each would
	// hold a connection that opening a board needs.
	turn chan struct{}
}

// Open connects and brings the database up to date.
func Open(ctx context.Context, url string) (*DB, error) {
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		return nil, fmt.Errorf("the database URL: %w", err)
	}
	// Each connection takes a few MB in the database. Anything in the URL wins.
	if !strings.Contains(url, "pool_max_conns") {
		cfg.MaxConns = 5
	}
	if !strings.Contains(url, "pool_max_conn_idle_time") {
		cfg.MaxConnIdleTime = time.Minute
	}
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, err
	}
	d := &DB{pool: pool, turn: make(chan struct{}, 1)}
	if err := d.wait(ctx); err != nil {
		pool.Close()
		return nil, fmt.Errorf("the database doesn’t answer: %w", err)
	}
	if err := d.migrate(ctx); err != nil {
		pool.Close()
		return nil, fmt.Errorf("updating the database: %w", err)
	}
	return d, nil
}

func (d *DB) Close() { d.pool.Close() }

// Size is what the database takes on the disk, in bytes.
func (d *DB) Size(ctx context.Context) (n int64, err error) {
	err = d.pool.QueryRow(ctx, "SELECT pg_database_size(current_database())").Scan(&n)
	return n, err
}

func (d *DB) Ping(ctx context.Context) error { return d.pool.Ping(ctx) }

// wait gives a database that starts along with the app time to get ready.
func (d *DB) wait(ctx context.Context) (err error) {
	for range 60 {
		var refused *pgconn.PgError
		// 57P03: it is starting up. Any other answer, such as a wrong password, is final.
		if err = d.Ping(ctx); err == nil || errors.As(err, &refused) && refused.Code != "57P03" {
			return err
		}
		select {
		case <-ctx.Done():
			return err
		case <-time.After(500 * time.Millisecond):
		}
	}
	return err
}

func (d *DB) migrate(ctx context.Context) error {
	dir, err := subFS()
	if err != nil {
		return err
	}
	conn := stdlib.OpenDBFromPool(d.pool)
	defer conn.Close()
	locker, err := lock.NewPostgresSessionLocker()
	if err != nil {
		return err
	}
	p, err := goose.NewProvider(goose.DialectPostgres, conn, dir, goose.WithSessionLocker(locker),
		goose.WithGoMigrations(goose.NewGoMigration(8, &goose.GoFunc{RunTx: giveCodes}, nil)))
	if err != nil {
		return err
	}
	done, err := p.Up(ctx)
	for _, r := range done {
		slog.Info("database updated", "step", r.Source.Version)
	}
	if err != nil {
		return err
	}
	// Later versions can have changed anything, so this one could fail or do damage.
	has, knows, err := p.GetVersions(ctx)
	if err == nil && has > knows {
		err = core.ErrNewer
	}
	return err
}

type txKey struct{}

// q returns the queries to use: inside the transaction in ctx, or on the pool.
func (d *DB) q(ctx context.Context) *db.Queries { return db.New(d.conn(ctx)) }

func (d *DB) conn(ctx context.Context) db.DBTX {
	if tx, ok := ctx.Value(txKey{}).(pgx.Tx); ok {
		return checked{tx}
	}
	return checked{d.pool}
}

func (d *DB) InTx(ctx context.Context, fn func(context.Context) error) error {
	return d.in(ctx, pgx.TxOptions{}, fn)
}

func (d *DB) InSnapshot(ctx context.Context, fn func(context.Context) error) error {
	return d.in(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly}, fn)
}

func (d *DB) in(ctx context.Context, o pgx.TxOptions, fn func(context.Context) error) error {
	if _, ok := ctx.Value(txKey{}).(pgx.Tx); ok {
		return fn(ctx)
	}
	if o.AccessMode != pgx.ReadOnly {
		select {
		case d.turn <- struct{}{}:
			defer func() { <-d.turn }()
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	return pgx.BeginTxFunc(ctx, d.pool, o, func(tx pgx.Tx) error {
		return fn(context.WithValue(ctx, txKey{}, tx))
	})
}

// translate turns database errors into ones the modules know.
func translate(err error, what string) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return core.NotFound("That %s doesn’t exist.", what)
	}
	var pe *pgconn.PgError
	if errors.As(err, &pe) && pe.Code == "23505" {
		return core.Conflict("That %s already exists.", what)
	}
	return err
}

// Journal

func (d *DB) Lock(ctx context.Context, owner core.ID) error { return d.q(ctx).LockStream(ctx, owner) }

func (d *DB) LastSeq(ctx context.Context, owner core.ID) (int64, error) {
	return d.q(ctx).LastSeq(ctx, owner)
}

func (d *DB) Append(ctx context.Context, owner core.ID, e core.Event) (core.Event, error) {
	q := d.q(ctx)
	seq, err := q.NextSeq(ctx, owner)
	if err != nil {
		return e, err
	}
	e.Seq = seq
	payload, err := json.Marshal(e)
	if err != nil {
		return e, err
	}
	if err := q.InsertEvent(ctx, db.InsertEventParams{OwnerID: owner, Seq: seq, Payload: payload, CreatedAt: e.At}); err != nil {
		return e, err
	}
	if ids := e.Things(); len(ids) > 0 {
		if err := q.InsertEventThings(ctx, db.InsertEventThingsParams{OwnerID: owner, Seq: seq, Ids: ids}); err != nil {
			return e, err
		}
	}
	if !e.Unseen() {
		return e, nil
	}
	return e, q.InsertUnseen(ctx, db.InsertUnseenParams{OwnerID: owner, Seq: seq, BoardID: e.BoardID, ExceptPerson: e.SeenBy()})
}

func (d *DB) Forget(ctx context.Context, owner core.ID, e core.Event) error {
	q := d.q(ctx)
	seqs, err := q.EventsAbout(ctx, db.EventsAboutParams{OwnerID: owner, Before: e.Seq, Ids: e.Gone()})
	if err != nil {
		return err
	}
	// One at a time, because some can be large.
	for _, seq := range seqs {
		payload, err := q.Event(ctx, db.EventParams{OwnerID: owner, Seq: seq})
		if err != nil {
			return err
		}
		var was core.Event
		if err := json.Unmarshal(payload, &was); err != nil {
			return err
		}
		kept, changed := was.Without(e)
		if !changed {
			continue
		}
		now, err := json.Marshal(kept)
		if err != nil {
			return err
		}
		if err := q.UpdateEvent(ctx, db.UpdateEventParams{Payload: now, OwnerID: owner, Seq: seq}); err != nil {
			return err
		}
	}
	return nil
}

func (d *DB) Since(ctx context.Context, owner core.ID, seq int64, limit, size int) ([]core.Event, bool, error) {
	rows, err := d.q(ctx).EventsSince(ctx, db.EventsSinceParams{OwnerID: owner, Seq: seq, Limit: int32(limit), Size: int64(size)})
	if err != nil {
		return nil, false, err
	}
	out := make([]core.Event, len(rows))
	for i, r := range rows {
		if err := json.Unmarshal(r, &out[i]); err != nil {
			return nil, false, err
		}
	}
	if len(out) > 0 {
		return out, out[0].Seq == seq+1, nil
	}
	last, err := d.LastSeq(ctx, owner)
	return nil, last <= seq, err
}

func (d *DB) Told(ctx context.Context, owner, board core.ID, after, before int64, limit int) ([]core.Event, error) {
	rows, err := d.q(ctx).EventsTold(ctx, db.EventsToldParams{OwnerID: owner, After: after, Before: before, Board: string(board), Limit: int32(limit)})
	if err != nil {
		return nil, err
	}
	return told(rows)
}

func (d *DB) Unseen(ctx context.Context, person, board core.ID, limit int) ([]core.Event, error) {
	rows, err := d.q(ctx).EventsUnseen(ctx, db.EventsUnseenParams{PersonID: person, BoardID: board, Max: int32(limit)})
	if err != nil {
		return nil, err
	}
	return told(rows)
}

func (d *DB) See(ctx context.Context, person, board core.ID, s core.Seen) (int64, error) {
	return d.q(ctx).SeeEvents(ctx, db.SeeEventsParams{PersonID: person, BoardID: board, After: s.After, Through: s.Through})
}

// told reads events that come newest first, and puts them in order.
func told(rows [][]byte) ([]core.Event, error) {
	out := make([]core.Event, len(rows))
	for i, r := range rows {
		e := &out[len(rows)-1-i]
		if err := json.Unmarshal(r, e); err != nil {
			return nil, err
		}
		e.Changes = []core.Change{}
	}
	return out, nil
}

func (d *DB) Prune(ctx context.Context, olderThan time.Time) error {
	return d.q(ctx).PruneEvents(ctx, olderThan)
}

// ending runs a change that can end somebody's access. When it changed
// anything, those who listen are told to check, before any later event.
func (d *DB) ending(ctx context.Context, fn func(*db.Queries) (int64, error)) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		n, err := fn(d.q(ctx))
		if err != nil || n == 0 {
			return err
		}
		return d.q(ctx).NotifyEvent(ctx, " 0") // no owner, see core.Feed
	})
}

// Listen implements core.Feed with LISTEN and NOTIFY.
func (d *DB) Listen(ctx context.Context, notify func(core.ID, int64)) error {
	c, err := d.pool.Acquire(ctx)
	if err != nil {
		return err
	}
	// The connection keeps listening, so it must not go back to the pool.
	conn := c.Hijack()
	defer conn.Close(context.WithoutCancel(ctx))
	if _, err := conn.Exec(ctx, "LISTEN events"); err != nil {
		return err
	}
	// Something may have been missed while nobody listened.
	notify("", 0)
	for {
		n, err := conn.WaitForNotification(ctx)
		if err != nil {
			return err
		}
		owner, s, _ := strings.Cut(n.Payload, " ")
		seq, err := strconv.ParseInt(s, 10, 64)
		if err != nil {
			continue
		}
		notify(core.ID(owner), seq)
	}
}

// Dump and Load are for copying everything to or from another database.

func (d *DB) Dump(ctx context.Context) (*sql.Tx, error) {
	return stdlib.OpenDBFromPool(d.pool).BeginTx(ctx, &sql.TxOptions{Isolation: sql.LevelRepeatableRead, ReadOnly: true})
}

func (d *DB) Load(ctx context.Context) (*sql.Tx, error) {
	return stdlib.OpenDBFromPool(d.pool).BeginTx(ctx, nil)
}
