package sqlite_test

import (
	"path/filepath"
	"testing"

	"github.com/ubermuda/boardie/internal/sqlite"
	"github.com/ubermuda/boardie/internal/storetest"
)

func TestStore(t *testing.T) {
	storetest.Run(t, func(t testing.TB) storetest.DB {
		d, err := sqlite.Open(t.Context(), sqlite.Scheme+filepath.Join(t.TempDir(), "boardie.db"))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(d.Close)
		return d
	})
}
