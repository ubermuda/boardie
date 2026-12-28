package storetest

import (
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/core"
)

// testSeats counts those who can sign in or have an invite that works, in all teams.
func testSeats(t *testing.T, f *fixture) {
	db, ctx, two, now := f.db, f.ctx, core.NewID(), core.Now()
	_, linda := f.with(t, f.board(t).Board.ID, "Linda", core.Read)
	f.person(t, two, two, "Sam")
	fails(t, second(db.Seats(ctx, now)), core.KindNotFound)
	ok(t, db.SetSeats(ctx, 3))
	ok(t, db.SetSeats(ctx, 5))
	equal(t, must(db.Seats(ctx, now))(t), beta.Seats{Total: 5})
	for i, id := range []core.ID{linda, two} {
		p := must(db.Person(ctx, id))(t)
		p.Email, p.PasswordHash = string(id)+"@example.com", "hash"
		ok(t, db.UpdatePerson(ctx, p))
		equal(t, must(db.Seats(ctx, now))(t), beta.Seats{Total: 5, In: i + 1})
	}

	// An invite has a seat until it runs out, and only one for somebody who can sign in.
	flo, soon := core.NewID(), now.Add(time.Hour)
	f.person(t, f.owner, flo, "Flo")
	ok(t, db.SetInvite(ctx, flo, []byte("flo"), &soon, ""))
	ok(t, db.SetInvite(ctx, linda, []byte("linda"), &soon, ""))
	equal(t, must(db.Seats(ctx, now))(t), beta.Seats{Total: 5, In: 2, Invited: 1})
	equal(t, must(db.Seats(ctx, soon))(t), beta.Seats{Total: 5, In: 2})
	ok(t, db.RemovePerson(ctx, flo, now))
	equal(t, must(db.Seats(ctx, now))(t), beta.Seats{Total: 5, In: 2})
	ok(t, db.RemoveSeats(ctx))
	fails(t, second(db.Seats(ctx, now)), core.KindNotFound)
}
