package postgres_test

import (
	"testing"

	"kanban/internal/postgres/pgtest"
	"kanban/internal/storetest"
)

func TestStore(t *testing.T) {
	storetest.Run(t, func(t testing.TB) storetest.DB { return pgtest.Open(t) })
}
