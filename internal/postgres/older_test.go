package postgres_test

import (
	"database/sql"
	"testing"

	"github.com/ubermuda/boardie/internal/postgres"
	"github.com/ubermuda/boardie/internal/postgres/pgtest"
	"github.com/ubermuda/boardie/internal/storetest"
)

func TestUpdateToSeveralPeople(t *testing.T) {
	url := pgtest.URL(t)
	old, err := sql.Open("pgx", url)
	if err != nil {
		t.Fatal(err)
	}
	if err := postgres.UpTo(t.Context(), old, 17); err != nil {
		t.Fatal(err)
	}
	for _, q := range storetest.BeforePeople {
		if _, err := old.ExecContext(t.Context(), q); err != nil {
			t.Fatalf("%v: %s", err, q)
		}
	}
	old.Close()
	d, err := postgres.Open(t.Context(), url)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	storetest.AfterPeople(t, d)
}
