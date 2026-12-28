package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/gofrs/flock"
)

var errInUse = errors.New("another Boardie server uses this database")

// lock marks the file as in use by a server.
func lock(path string) (unlock func() error, err error) {
	l := flock.New(path+".lock", flock.SetPermissions(0o600))
	ok, err := l.TryLock()
	if err != nil {
		return nil, fmt.Errorf("marking the database as in use: %w", err)
	}
	if !ok {
		return nil, errInUse
	}
	return l.Unlock, nil
}

// Claim keeps other servers off the database until release is called, or this
// program ends. One that is just stopping gets some time for that.
func Claim(ctx context.Context, address string, patience time.Duration) (release func() error, err error) {
	path, err := prepare(address)
	if err != nil {
		return nil, err
	}
	for end, told := time.Now().Add(patience), false; ; {
		release, err = lock(path)
		if !errors.Is(err, errInUse) || time.Now().After(end) {
			return release, err
		}
		if !told {
			told = true
			slog.Info("waiting for the other server on this database to stop")
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

// Dump and Load are for copying everything to or from another database.

func (d *DB) Dump(ctx context.Context) (*sql.Tx, error) { return d.read.BeginTx(ctx, nil) }

func (d *DB) Load(ctx context.Context) (*sql.Tx, error) { return d.write.BeginTx(ctx, nil) }

// Exists returns an error when there is no database at an address. Open would make one.
func Exists(address string) error {
	path := strings.TrimPrefix(address, Scheme)
	info, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) || err == nil && (info.IsDir() || info.Size() == 0) {
		return fmt.Errorf("there is no database at %s", path)
	}
	return err
}

// Backup writes a copy of a database as it is at one moment. The server can keep running,
// also one of another version, because nothing is brought up to date.
func Backup(ctx context.Context, address string, w io.Writer) error {
	if err := Exists(address); err != nil {
		return err
	}
	path, err := prepare(address)
	if err != nil {
		return err
	}
	d, err := connect(path, true)
	if err != nil {
		return err
	}
	defer d.Close()
	f, err := os.CreateTemp(filepath.Dir(path), "backup-*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	// It accepts a file that exists as long as it is empty.
	if _, err := d.ExecContext(ctx, "VACUUM INTO ?", f.Name()); err != nil {
		return fmt.Errorf("copying the database: %w", err)
	}
	_, err = io.Copy(w, f)
	return err
}

// Restore replaces the database with a copy that Backup made. The copy is read
// and checked completely before anything is replaced.
func Restore(ctx context.Context, address string, r io.Reader) error {
	path, err := prepare(address)
	if err != nil {
		return err
	}
	unlock, err := lock(path)
	if err != nil {
		return err
	}
	defer unlock()
	f, err := os.CreateTemp(filepath.Dir(path), "restore-*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name()) // does nothing once it has its new name
	defer f.Close()
	if _, err := io.Copy(f, r); err != nil {
		return err
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if err := check(ctx, f.Name()); err != nil {
		return fmt.Errorf("this isn't a complete backup, so nothing was replaced: %w", err)
	}
	// What these hold belongs to the old file, and would damage the new one.
	for _, end := range []string{"-wal", "-shm"} {
		if err := os.Remove(path + end); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return os.Rename(f.Name(), path)
}

func check(ctx context.Context, path string) error {
	c, err := sql.Open("sqlite", fileURL(path)+"?mode=ro&immutable=1")
	if err != nil {
		return err
	}
	defer c.Close()
	// When less than a page is missing at the end, SQLite reads zeros there and says nothing.
	var size int64
	if err := c.QueryRowContext(ctx, "SELECT page_count * page_size FROM pragma_page_count, pragma_page_size").Scan(&size); err != nil {
		return err
	}
	if info, err := os.Stat(path); err != nil {
		return err
	} else if info.Size() < size {
		return errors.New("the end is missing")
	}
	var result string
	if err := c.QueryRowContext(ctx, "PRAGMA quick_check(1)").Scan(&result); err != nil {
		return err
	}
	if result != "ok" {
		return errors.New(result)
	}
	var boards int
	return c.QueryRowContext(ctx, "SELECT count(*) FROM boards").Scan(&boards)
}

// prepare makes the folder and the file when they aren't there yet. Only the
// user that runs the server may read them. SQLite gives the files beside the
// database the same permissions.
func prepare(address string) (string, error) {
	path := strings.TrimPrefix(address, Scheme)
	if path == "" || strings.HasPrefix(path, "//") || strings.Contains(path, "?") {
		return "", fmt.Errorf("the address of a SQLite database is a file, such as %s/data/db/boardie.db", Scheme)
	}
	path, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return "", fmt.Errorf("the folder for the database: %w", err)
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return "", fmt.Errorf("the database: %w", err)
	}
	return path, f.Close()
}
