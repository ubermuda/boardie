package storetest

import (
	"fmt"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/access"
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

func testWaiting(t *testing.T, f *fixture) {
	db, ctx, now := f.db, f.ctx, core.Now()
	add := func(email string, at time.Time) beta.Waiting {
		w := beta.Waiting{ID: core.NewID(), Email: email, At: at}
		ok(t, db.AddWaiting(ctx, w))
		return w
	}
	noor, eve, old := add("noor@example.com", now), add("eve@example.com", now.Add(-time.Hour)), add("old@example.com", now.Add(-48*time.Hour))
	add("Noor@example.com", now.Add(-time.Minute)) // is there already
	equal(t, fmt.Sprint(must(db.Waiting(ctx))(t)), fmt.Sprint([]beta.Waiting{old, eve, noor}))
	equal(t, must(db.WaitingByEmail(ctx, "NOOR@example.com"))(t).ID, noor.ID)
	ok(t, db.RemoveOldWaiting(ctx, now.Add(-24*time.Hour)))
	equal(t, fmt.Sprint(must(db.Waiting(ctx))(t)), fmt.Sprint([]beta.Waiting{eve, noor}))
	ok(t, db.RemoveWaiting(ctx, eve.ID))
	equal(t, fmt.Sprint(must(db.Waiting(ctx))(t)), fmt.Sprint([]beta.Waiting{noor}))
	fails(t, second(db.WaitingByEmail(ctx, "eve@example.com")), core.KindNotFound)
}

// testInvites has invites sent by email, and who agreed to the terms.
func testInvites(t *testing.T, f *fixture) {
	db, ctx, now := f.db, f.ctx, core.Now()
	before := now.Add(-time.Hour)
	in := func(team core.ID, name string, until time.Time) access.Person {
		id := core.NewID()
		if team == "" {
			team = id
		}
		p := access.Person{PersonRef: core.PersonRef{ID: id, Name: name, Color: "blue"}, OwnerID: team, InviteUntil: &until, InviteEmail: name + "@example.com", CreatedAt: now}
		ok(t, db.InsertPerson(ctx, p, []byte(id)))
		equal(t, must(db.Person(ctx, id))(t).InviteEmail, p.InviteEmail)
		return p
	}
	old, fresh, came := in("", "old", before.Add(-time.Minute)), in("", "fresh", now), in("", "came", before.Add(-time.Minute))
	member, later := in(f.owner, "member", before.Add(-time.Minute)), in(f.owner, "later", now)
	teams := must(db.InvitedTeams(ctx))(t)
	equal(t, len(teams), 3)

	came.PasswordHash = "hash"
	ok(t, db.UpdatePerson(ctx, came))
	ok(t, db.AcceptTerms(ctx, access.Accepted{Person: came.ID, Version: "1", At: now}))
	ok(t, db.AcceptTerms(ctx, access.Accepted{Person: came.ID, Version: "1", At: now.Add(time.Hour)})) // the first time counts
	ok(t, db.AcceptTerms(ctx, access.Accepted{Person: member.ID, Version: "2", At: now.Add(time.Minute)}))
	equal(t, must(db.HasAccepted(ctx, came.ID, "1"))(t), true)
	equal(t, must(db.HasAccepted(ctx, came.ID, "2"))(t), false)
	equal(t, must(db.HasAccepted(ctx, fresh.ID, "1"))(t), false)
	equal(t, fmt.Sprint(must(db.AcceptedTerms(ctx))(t)), fmt.Sprint([]access.Accepted{{Person: came.ID, Version: "1", At: now}, {Person: member.ID, Version: "2", At: now.Add(time.Minute)}}))

	// Only a team that nobody came into goes.
	ok(t, db.ForgetInvites(ctx, before))
	fails(t, second(db.Person(ctx, old.ID)), core.KindNotFound)
	must(db.Person(ctx, came.ID))(t)
	equal(t, must(db.Person(ctx, member.ID))(t).InviteEmail, "")
	equal(t, must(db.Person(ctx, later.ID))(t).InviteEmail, "later@example.com")
	if teams = must(db.InvitedTeams(ctx))(t); len(teams) != 1 || teams[0].ID != fresh.ID {
		t.Fatalf("%+v", teams)
	}
	fails(t, db.DeleteInvited(ctx, came.ID), core.KindNotFound)
	fails(t, db.DeleteInvited(ctx, later.ID), core.KindNotFound)
	ok(t, db.DeleteInvited(ctx, fresh.ID))
	fails(t, second(db.Person(ctx, fresh.ID)), core.KindNotFound)

	// Nothing of it stays with somebody who is removed.
	ok(t, db.RemovePerson(ctx, member.ID, now))
	ok(t, db.RemovePerson(ctx, later.ID, now))
	equal(t, len(must(db.AcceptedTerms(ctx))(t)), 1)
}
