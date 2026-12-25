// Package dbtest gives tests an empty database each. It is PostgreSQL, or
// SQLite with BOARDIE_TEST_DATABASE=sqlite.
package dbtest

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/ubermuda/boardie/internal/database"
	"github.com/ubermuda/boardie/internal/postgres/pgtest"
	"github.com/ubermuda/boardie/internal/sqlite"
)

// URL returns the address of a new, empty database.
func URL(t testing.TB) string {
	t.Helper()
	switch kind := os.Getenv("BOARDIE_TEST_DATABASE"); kind {
	case "", "postgres":
		return pgtest.URL(t)
	case "sqlite":
		return SQLite(t)
	default:
		t.Fatalf("BOARDIE_TEST_DATABASE is postgres or sqlite, not %q", kind)
		return ""
	}
}

// SQLite returns the address of a new file.
func SQLite(t testing.TB) string {
	return sqlite.Scheme + filepath.Join(t.TempDir(), "boardie.db")
}

// Open opens the database at an address until the test ends.
func Open(t testing.TB, address string) database.DB {
	t.Helper()
	d, err := database.Open(t.Context(), address)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(d.Close)
	return d
}
