// Package sqlite is the SQLite side of the data layer, for installs that want
// one program and one file. It passes the same tests as the postgres package,
// in internal/storetest.
//
// SQLite takes one change at a time, which costs nothing here: changes of one
// owner always wait for each other. Reading never waits, thanks to the
// write-ahead log.
package sqlite

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/pressly/goose/v3"
	"modernc.org/sqlite"
	sqlite3 "modernc.org/sqlite/lib"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/sqlite/db"
)

//go:embed migrations/*.sql
var migrations embed.FS

// Scheme starts the address of a SQLite database, such as sqlite:/data/db/boardie.db.
const Scheme = "sqlite:"

// SQLite's own lower only knows the letters of English.
func init() {
	sqlite.MustRegisterDeterministicScalarFunction("fold", 1, func(_ *sqlite.FunctionContext, args []driver.Value) (driver.Value, error) {
		s, _ := args[0].(string)
		return strings.ToLower(s), nil
	})
}

type DB struct {
	path        string
	write, read *sql.DB
	turn        chan struct{} // changes go first come, first served

	mu        sync.Mutex
	listeners map[chan notice]struct{}
}

type notice struct {
	owner core.ID
	seq   int64
}

// Open opens the file, or creates it, and brings it up to date.
func Open(ctx context.Context, address string) (*DB, error) {
	path, err := prepare(address)
	if err != nil {
		return nil, err
	}
	d := &DB{path: path, turn: make(chan struct{}, 1), listeners: map[chan notice]struct{}{}}
	if d.write, err = connect(path, true); err != nil {
		return nil, err
	}
	d.write.SetMaxOpenConns(1)
	if err := d.migrate(ctx); err != nil {
		d.write.Close()
		return nil, fmt.Errorf("updating the database: %w", err)
	}
	if d.read, err = connect(path, false); err != nil {
		d.write.Close()
		return nil, err
	}
	d.read.SetMaxOpenConns(4)
	d.read.SetMaxIdleConns(4)
	d.read.SetConnMaxIdleTime(time.Minute) // each one keeps up to 1 MB of the file in memory
	return d, nil
}

func connect(path string, write bool) (*sql.DB, error) {
	q := url.Values{
		"_pragma": {
			"busy_timeout(5000)", // for another program, such as boardie reset-password
			"journal_mode(WAL)",
			"synchronous(FULL)", // a saved change survives a power cut
			"foreign_keys(ON)",
			"cache_size(-1000)",
			"journal_size_limit(4194304)",
		},
		"_time_integer_format": {"unix_micro"},
		"_inttotime":           {"1"},
	}
	if write {
		// Waiting for the lock at the start can't fail halfway.
		q.Set("_txlock", "immediate")
	} else {
		q.Add("_pragma", "query_only(ON)")
	}
	c, err := sqlite.NewConnector(fileURL(path) + "?" + q.Encode())
	if err != nil {
		return nil, err
	}
	return sql.OpenDB(keeping{c}), nil
}

func fileURL(path string) string { return "file:" + (&url.URL{Path: path}).EscapedPath() }

func (d *DB) migrate(ctx context.Context) error {
	dir, err := fs.Sub(migrations, "migrations")
	if err != nil {
		return err
	}
	p, err := goose.NewProvider(goose.DialectSQLite3, d.write, dir)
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

func (d *DB) Close() {
	d.read.Close()
	d.write.Close()
}

// Size is what the database takes on the disk, in bytes.
func (d *DB) Size(ctx context.Context) (n int64, err error) {
	err = d.read.QueryRowContext(ctx, "SELECT page_count * page_size FROM pragma_page_count, pragma_page_size").Scan(&n)
	return n, err
}

func (d *DB) Ping(ctx context.Context) error { return d.read.PingContext(ctx) }

type txKey struct{}

type tx struct {
	*sql.Tx
	notices []notice
}

// q returns the queries to use: inside the transaction in ctx, or on their own.
func (d *DB) q(ctx context.Context) *db.Queries {
	if t, ok := ctx.Value(txKey{}).(*tx); ok {
		return db.New(t.Tx)
	}
	return db.New(either{d})
}

// either sends each query to the connection that changes things, or to one
// that only reads.
type either struct{ d *DB }

func (e either) pick(query string) *sql.DB {
	// Each query starts with a line with its name.
	if _, body, ok := strings.Cut(query, "\n"); ok && strings.HasPrefix(body, "SELECT") {
		return e.d.read
	}
	return e.d.write
}

func (e either) ExecContext(ctx context.Context, q string, args ...any) (sql.Result, error) {
	return e.d.write.ExecContext(ctx, q, args...)
}

func (e either) PrepareContext(ctx context.Context, q string) (*sql.Stmt, error) {
	return e.pick(q).PrepareContext(ctx, q)
}

func (e either) QueryContext(ctx context.Context, q string, args ...any) (*sql.Rows, error) {
	return e.pick(q).QueryContext(ctx, q, args...)
}

func (e either) QueryRowContext(ctx context.Context, q string, args ...any) *sql.Row {
	return e.pick(q).QueryRowContext(ctx, q, args...)
}

func (d *DB) InTx(ctx context.Context, fn func(context.Context) error) error {
	if _, ok := ctx.Value(txKey{}).(*tx); ok {
		return fn(ctx)
	}
	select {
	case d.turn <- struct{}{}:
		defer func() { <-d.turn }()
	case <-ctx.Done():
		return ctx.Err()
	}
	t, err := d.in(ctx, d.write, fn)
	if err == nil {
		d.tell(t.notices)
	}
	return err
}

func (d *DB) InSnapshot(ctx context.Context, fn func(context.Context) error) error {
	if _, ok := ctx.Value(txKey{}).(*tx); ok {
		return fn(ctx)
	}
	_, err := d.in(ctx, d.read, fn)
	return err
}

func (d *DB) in(ctx context.Context, on *sql.DB, fn func(context.Context) error) (*tx, error) {
	s, err := on.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer s.Rollback() // does nothing after a commit
	t := &tx{Tx: s}
	if err := fn(context.WithValue(ctx, txKey{}, t)); err != nil {
		return nil, err
	}
	return t, s.Commit()
}

// translate turns database errors into ones the modules know.
func translate(err error, what string) error {
	if errors.Is(err, sql.ErrNoRows) {
		return core.NotFound("That %s doesn’t exist.", what)
	}
	var e *sqlite.Error
	if errors.As(err, &e) && (e.Code() == sqlite3.SQLITE_CONSTRAINT_PRIMARYKEY || e.Code() == sqlite3.SQLITE_CONSTRAINT_UNIQUE) {
		return core.Conflict("That %s already exists.", what)
	}
	return err
}

// Journal

// Lock has nothing to do: a transaction that changes things is the only one.
func (d *DB) Lock(context.Context, core.ID) error { return nil }

func (d *DB) LastSeq(ctx context.Context, owner core.ID) (int64, error) {
	return d.q(ctx).LastSeq(ctx, owner)
}

func (d *DB) Append(ctx context.Context, owner core.ID, e core.Event) (core.Event, error) {
	t, ok := ctx.Value(txKey{}).(*tx)
	if !ok {
		err := d.InTx(ctx, func(ctx context.Context) (err error) {
			e, err = d.Append(ctx, owner, e)
			return err
		})
		return e, err
	}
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
	if err := q.InsertEvent(ctx, db.InsertEventParams{OwnerID: owner, Seq: seq, Payload: string(payload), CreatedAt: e.At}); err != nil {
		return e, err
	}
	if ids := e.Things(); len(ids) > 0 {
		list, err := json.Marshal(ids)
		if err != nil {
			return e, err
		}
		if err := q.InsertEventThings(ctx, db.InsertEventThingsParams{OwnerID: owner, Seq: seq, Ids: string(list)}); err != nil {
			return e, err
		}
	}
	if e.Unseen() {
		if err := q.InsertUnseen(ctx, db.InsertUnseenParams{OwnerID: owner, Seq: seq, BoardID: e.BoardID, ExceptPerson: e.SeenBy()}); err != nil {
			return e, err
		}
	}
	t.notices = append(t.notices, notice{owner, seq})
	return e, nil
}

func (d *DB) Forget(ctx context.Context, owner core.ID, e core.Event) error {
	q := d.q(ctx)
	ids, err := json.Marshal(e.Gone())
	if err != nil {
		return err
	}
	seqs, err := q.EventsAbout(ctx, db.EventsAboutParams{OwnerID: owner, Before: e.Seq, Ids: string(ids)})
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
		if err := json.Unmarshal([]byte(payload), &was); err != nil {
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
		if err := q.UpdateEvent(ctx, db.UpdateEventParams{Payload: string(now), OwnerID: owner, Seq: seq}); err != nil {
			return err
		}
	}
	return nil
}

func (d *DB) Since(ctx context.Context, owner core.ID, seq int64, limit, size int) ([]core.Event, bool, error) {
	rows, err := d.q(ctx).EventsSince(ctx, db.EventsSinceParams{OwnerID: owner, Seq: seq, Limit: int64(limit), Size: int64(size)})
	if err != nil {
		return nil, false, err
	}
	out := make([]core.Event, len(rows))
	for i, r := range rows {
		if err := json.Unmarshal([]byte(r), &out[i]); err != nil {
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
	rows, err := d.q(ctx).EventsTold(ctx, db.EventsToldParams{OwnerID: owner, After: after, Before: before, Board: string(board), Max: int64(limit)})
	if err != nil {
		return nil, err
	}
	return told(rows)
}

func (d *DB) Unseen(ctx context.Context, person, board core.ID, limit int) ([]core.Event, error) {
	rows, err := d.q(ctx).EventsUnseen(ctx, db.EventsUnseenParams{PersonID: person, BoardID: board, Max: int64(limit)})
	if err != nil {
		return nil, err
	}
	return told(rows)
}

func (d *DB) See(ctx context.Context, person, board core.ID, s core.Seen) (int64, error) {
	return d.q(ctx).SeeEvents(ctx, db.SeeEventsParams{PersonID: person, BoardID: board, After: s.After, Through: s.Through})
}

// told reads events that come newest first, and puts them in order.
func told(rows []string) ([]core.Event, error) {
	out := make([]core.Event, len(rows))
	for i, r := range rows {
		e := &out[len(rows)-1-i]
		if err := json.Unmarshal([]byte(r), e); err != nil {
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
		t := ctx.Value(txKey{}).(*tx)
		t.notices = append(t.notices, notice{}) // no owner, see core.Feed
		return nil
	})
}

// Listen implements core.Feed. Everything that publishes events is in this
// program, because a server claims the file for itself.
func (d *DB) Listen(ctx context.Context, notify func(core.ID, int64)) error {
	c := make(chan notice, 256)
	d.mu.Lock()
	d.listeners[c] = struct{}{}
	d.mu.Unlock()
	defer func() {
		d.mu.Lock()
		delete(d.listeners, c)
		d.mu.Unlock()
	}()
	// Something may have been missed while nobody listened.
	notify("", 0)
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case n := <-c:
			notify(n.owner, n.seq)
		}
	}
}

// tell passes notices on without ever waiting for who listens. Someone who is
// far behind misses the oldest one, and is told to catch up with everything.
func (d *DB) tell(all []notice) {
	d.mu.Lock()
	defer d.mu.Unlock()
	for c := range d.listeners {
		for _, n := range all {
			select {
			case c <- n:
			default:
				select {
				case <-c:
				default:
				}
				c <- notice{} // only this function adds to it, so there is room now
			}
		}
	}
}
