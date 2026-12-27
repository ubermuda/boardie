package storetest

import (
	"context"
	"testing"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/live"
)

const (
	olderOwner = "0198c0de-0000-7000-8000-000000000001"
	olderBoard = "0198c0de-0000-7000-8000-000000000002"
	olderPut   = "0198c0de-0000-7000-8000-000000000003" // an archived board
)

// BeforePeople is what an install had before more than one person could use it. The files in
// migrations never change, so neither does this.
var BeforePeople = []string{
	`INSERT INTO account (owner_id, email, password_hash, local_sign_in, oidc_issuer, oidc_subject, hidden_is_local, created_at)
	 VALUES ('` + olderOwner + `', 'sam@example.com', 'the hash', 'ask', 'https://id.example', 'sam', true, CURRENT_TIMESTAMP)`,
	`INSERT INTO boards (id, owner_id, code, name, color, created_at, archived_at) VALUES
	 ('` + olderBoard + `', '` + olderOwner + `', 'HOME', 'Home', 'blue', CURRENT_TIMESTAMP, NULL),
	 ('` + olderPut + `', '` + olderOwner + `', 'OLD', 'Old', 'blue', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)`,
	`INSERT INTO reset_links (hash, until) VALUES ('0123', CURRENT_TIMESTAMP)`,
	`INSERT INTO streams (owner_id, seq) VALUES ('` + olderOwner + `', 3)`,
	`INSERT INTO events (owner_id, seq, seen, created_at, payload) VALUES
	 ('` + olderOwner + `', 1, true, CURRENT_TIMESTAMP, '{"seq":1,"type":"card.created","boardId":"` + olderBoard + `","actor":{"name":"Claude","automated":true},"did":["seen"],"changes":[]}'),
	 ('` + olderOwner + `', 2, false, CURRENT_TIMESTAMP, '{"seq":2,"type":"card.created","boardId":"` + olderBoard + `","actor":{"name":"Claude","automated":true},"did":["not seen"],"changes":[]}'),
	 ('` + olderOwner + `', 3, true, CURRENT_TIMESTAMP, '{"seq":3,"type":"agent.changed","actor":{"name":"Owner","automated":false},"changes":[]}')`,
}

// AfterPeople checks that the one person who was there still has everything.
func AfterPeople(t *testing.T, db DB) {
	ctx := t.Context()
	a := must(db.Account(ctx))(t)
	if a.OwnerID != olderOwner || a.LocalSignIn != "ask" || !a.HiddenIsLocal {
		t.Fatalf("account: %+v", a)
	}
	p := must(db.PersonByEmail(ctx, "sam@example.com"))(t)
	if p.ID != olderOwner || !p.Owner() || p.PasswordHash != "the hash" || p.OIDCIssuer != "https://id.example" || p.OIDCSubject != "sam" || p.Invited() {
		t.Fatalf("owner: %+v", p)
	}
	as := func(id core.ID) context.Context {
		return core.WithActor(ctx, core.PersonActor(olderOwner, core.PersonRef{ID: id}))
	}
	s, me := boards.NewService(db, db, db, live.NewSigns()), as(olderOwner)
	all := must(s.Boards(me))(t)
	if len(all) != 1 || all[0].ID != olderBoard || all[0].Role != core.Admin {
		t.Fatalf("boards: %+v", all)
	}
	ok(t, s.RestoreBoard(me, olderPut))
	equal(t, len(must(s.Boards(me))(t)), 2)

	unseen := must(s.Unseen(me, olderBoard))(t).Events
	if len(unseen) != 1 || unseen[0].Seq != 2 || unseen[0].Did[0] != "not seen" || unseen[0].Actor.PersonID != olderOwner || unseen[0].Actor.For != "Owner" {
		t.Fatalf("not seen yet: %+v", unseen)
	}
	events, _, err := db.Since(ctx, olderOwner, 0, 10, 1<<20)
	ok(t, err)
	everyone := func(core.ID) bool { return true }
	if other := core.NewID(); len(events) < 3 || !events[0].For(other, everyone) || events[2].For(other, everyone) || !events[2].For(olderOwner, everyone) {
		t.Fatalf("who events are for: %+v", events)
	}
}
