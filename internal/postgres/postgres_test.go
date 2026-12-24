package postgres_test

import (
	"testing"

	"github.com/ubermuda/boardie/internal/postgres/pgtest"
	"github.com/ubermuda/boardie/internal/storetest"
)

func TestStore(t *testing.T) {
	storetest.Run(t, func(t testing.TB) storetest.DB { return pgtest.Open(t) })
}
