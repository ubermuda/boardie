package sqlite

import (
	"io/fs"
	"path/filepath"
	"testing"

	"github.com/pressly/goose/v3"

	"github.com/ubermuda/boardie/internal/storetest"
)

func TestUpdateToSeveralPeople(t *testing.T) {
	path := filepath.Join(t.TempDir(), "boardie.db")
	old, err := connect(path, true)
	if err != nil {
		t.Fatal(err)
	}
	dir, err := fs.Sub(migrations, "migrations")
	if err != nil {
		t.Fatal(err)
	}
	p, err := goose.NewProvider(goose.DialectSQLite3, old, dir)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := p.UpTo(t.Context(), 9); err != nil {
		t.Fatal(err)
	}
	for _, q := range storetest.BeforePeople {
		if _, err := old.ExecContext(t.Context(), q); err != nil {
			t.Fatalf("%v: %s", err, q)
		}
	}
	old.Close()
	d, err := Open(t.Context(), Scheme+path)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	storetest.AfterPeople(t, d)
}
