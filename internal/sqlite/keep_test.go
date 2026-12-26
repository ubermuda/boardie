package sqlite

import (
	"context"
	"path/filepath"
	"testing"
)

func TestKeptQueries(t *testing.T) {
	d, err := Open(t.Context(), Scheme+filepath.Join(t.TempDir(), "boardie.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	// One connection, so every query below meets the ones before it.
	c, err := d.write.Conn(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	kept := func() (n int) {
		c.Raw(func(c any) error { n = len(c.(*conn).kept); return nil })
		return n
	}
	before := kept()

	const count = "WITH RECURSIVE n(i) AS (SELECT $1 UNION ALL SELECT i + 1 FROM n WHERE i < $1 + 2) SELECT i FROM n"
	read := func(from int, each func()) {
		t.Helper()
		rows, err := c.QueryContext(t.Context(), count, from)
		if err != nil {
			t.Fatal(err)
		}
		defer rows.Close()
		want := from
		for ; rows.Next(); want++ {
			var got int
			if err := rows.Scan(&got); err != nil || got != want {
				t.Fatalf("got %d instead of %d, %v", got, want, err)
			}
			each()
		}
		if rows.Err() != nil || want != from+3 {
			t.Fatalf("stopped at %d, %v", want, rows.Err())
		}
	}
	read(1, func() {})
	read(10, func() { read(20, func() {}) }) // the same query while it runs
	if n := kept() - before; n != 1 {
		t.Fatalf("%d are kept", n)
	}

	// One that stopped halfway, or failed, works the next time.
	ctx, cancel := context.WithCancel(t.Context())
	rows, err := c.QueryContext(ctx, count, 1)
	if err != nil {
		t.Fatal(err)
	}
	rows.Next()
	rows.Close()
	cancel()
	if _, err := c.QueryContext(ctx, count, 1); err == nil {
		t.Fatal("ran after its context ended")
	}
	read(30, func() {})

	// A change to a table also reaches the queries kept from before it.
	exec := func(q string, args ...any) error { _, err := c.ExecContext(t.Context(), q, args...); return err }
	const add = "INSERT INTO things VALUES ($1)"
	for _, err := range []error{
		exec("CREATE TABLE things (name TEXT PRIMARY KEY)"), exec(add, "a"),
	} {
		if err != nil {
			t.Fatal(err)
		}
	}
	if exec(add, "a") == nil {
		t.Fatal("added twice")
	}
	const all = "SELECT * FROM things WHERE name <> $1"
	columns := func() int {
		rows, err := c.QueryContext(t.Context(), all, "")
		if err != nil {
			t.Fatal(err)
		}
		defer rows.Close()
		names, _ := rows.Columns()
		if !rows.Next() {
			t.Fatal("no rows")
		}
		return len(names)
	}
	if n := columns(); n != 1 {
		t.Fatal(n)
	}
	if err := exec("ALTER TABLE things ADD COLUMN size INTEGER"); err != nil {
		t.Fatal(err)
	}
	if n := columns(); n != 2 {
		t.Fatal(n)
	}
}
