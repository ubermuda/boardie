package storetest

import (
	"testing"

	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/core"
)

// testSeats counts those who can sign in, in all teams.
func testSeats(t *testing.T, f *fixture) {
	db, ctx, two := f.db, f.ctx, core.NewID()
	_, linda := f.with(t, f.board(t).Board.ID, "Linda", core.Read)
	f.person(t, two, two, "Sam")
	fails(t, second(db.Seats(ctx)), core.KindNotFound)
	ok(t, db.SetSeats(ctx, 3))
	ok(t, db.SetSeats(ctx, 5))
	equal(t, must(db.Seats(ctx))(t), beta.Seats{Total: 5})
	for i, id := range []core.ID{linda, two} {
		p := must(db.Person(ctx, id))(t)
		p.Email, p.PasswordHash = string(id)+"@example.com", "hash"
		ok(t, db.UpdatePerson(ctx, p))
		equal(t, must(db.Seats(ctx))(t), beta.Seats{Total: 5, Taken: i + 1})
	}
	ok(t, db.RemoveSeats(ctx))
	fails(t, second(db.Seats(ctx)), core.KindNotFound)
}
