package storetest

import (
	"context"
	"encoding/json"
	"slices"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// What becomes of the boards of somebody who deletes their account.
func testDepart(t *testing.T, f *fixture) {
	v := f.board(t)
	todo := v.Lists[0].ID
	linda, one := f.with(t, v.Board.ID, "Linda", core.Admin)
	_, two := f.with(t, v.Board.ID, "Rita", core.Read)
	until := core.Now()
	noor := core.NewID()
	f.person(t, f.owner, noor, "Noor")
	ok(t, f.db.SetInvite(f.ctx, noor, []byte("code"), &until, "")) // she never came in

	alone := must(f.s.CreateBoard(linda, boards.NewBoard{Name: "Alone"}))(t).ID
	must(f.s.SetPerson(linda, alone, noor, core.Admin))(t)
	passed := must(f.s.CreateBoard(linda, boards.NewBoard{Name: "Passed"}))(t).ID
	must(f.s.SetPerson(linda, passed, f.owner, core.Read))(t)
	must(f.s.SetPerson(linda, passed, two, core.Write))(t)
	must(f.s.SetPerson(linda, passed, noor, core.Admin))(t)
	ok(t, f.s.ArchiveBoard(linda, passed))
	chosen := must(f.s.CreateBoard(linda, boards.NewBoard{Name: "Chosen"}))(t).ID
	must(f.s.SetPerson(linda, chosen, f.owner, core.Read))(t)
	must(f.s.SetPerson(linda, chosen, two, core.Write))(t)

	// Everything that names her, and some that only looks like it.
	c, other := f.add(t, todo, "a"), f.add(t, todo, "for Linda")
	me := "me"
	bot := agent(linda, "Codex")
	must(f.s.Assign(f.ctx, c.ID, string(one)))(t)
	said := must(f.s.CreateComment(linda, c.ID, nil, "Linda says hi"))(t)
	bots := must(f.s.CreateComment(bot, c.ID, nil, "beep"))(t)
	ok(t, f.s.DeleteComment(f.ctx, bots.ID))
	must(f.s.CreateComment(bot, c.ID, nil, "beep again"))(t)
	must(f.s.UpdateCard(f.ctx, other.ID, boards.CardPatch{Title: &me}))(t)

	fates := must(f.s.Fates(f.ctx, one))(t)
	var got []string
	for _, x := range fates {
		s := x.Board.Name
		if x.Deleted {
			s += " deleted"
		}
		for _, m := range x.Next {
			s += " to " + m.Name
		}
		got = append(got, s)
	}
	equal(t, strings.Join(got, ", "), "Alone deleted, Chosen to Rita to "+fates[1].Next[1].Name+", Passed to Rita to "+fates[1].Next[1].Name+", Work")

	fails(t, f.s.Depart(bot, nil), core.KindForbidden)
	a, _ := core.ActorFrom(linda)
	a.Name, a.Person = "Nobody", "Nobody"
	leaving := core.WithActor(linda, a)
	for _, not := range []core.ID{noor, one, core.NewID()} { // who isn't in, who leaves, and nobody
		fails(t, f.s.Depart(leaving, map[core.ID]core.ID{chosen: not}), core.KindConflict)
	}
	must(f.s.Board(linda, alone))(t)                                                  // nothing happened yet
	ok(t, f.s.Depart(leaving, map[core.ID]core.ID{chosen: f.owner, v.Board.ID: two})) // the last one has an admin
	ok(t, f.db.RemovePerson(f.ctx, one, core.Now()))
	ok(t, f.s.Rename(linda, "Nobody"))
	ok(t, f.db.RenameRemoved(f.ctx, one, "Nobody"))
	fails(t, second(f.s.CreateBoard(linda, boards.NewBoard{Name: "Late"})), core.KindUnauthorized)

	events, _, err := f.db.Since(f.ctx, f.owner, 0, 1000, 1<<20)
	ok(t, err)
	theirs := strings.NewReplacer("Linda says hi", "", "“for Linda”", "", `"title":"for Linda"`, "") // what people wrote
	named := 0
	for _, e := range events {
		raw := theirs.Replace(string(must(json.Marshal(e))(t)))
		if strings.Contains(raw, "Linda") {
			t.Errorf("event %d still has her name: %s", e.Seq, raw)
		}
		named += strings.Count(raw, "Nobody")
	}
	if named < 10 {
		t.Errorf("only %d places have the new name", named)
	}

	fails(t, second(f.s.Board(f.ctx, alone)), core.KindNotFound)
	people := must(f.db.BoardPeople(f.ctx, passed))(t)
	equal(t, len(people), 3)
	for _, p := range people {
		equal(t, p.Role, map[core.ID]core.Role{f.owner: core.Read, two: core.Admin, noor: core.Admin}[p.ID])
	}
	for board, role := range map[core.ID]core.Role{chosen: core.Write, v.Board.ID: core.Read} {
		people := must(f.db.BoardPeople(f.ctx, board))(t)
		equal(t, len(people), 2)
		for _, p := range people {
			equal(t, p.Role, map[core.ID]core.Role{f.owner: core.Admin, two: role}[p.ID])
		}
	}
	card := must(f.s.Card(f.ctx, c.ID))(t)
	if card.Card.Assignee != nil {
		t.Fatalf("still assigned to %+v", card.Card.Assignee)
	}
	equal(t, card.Comments[0].Text, said.Text) // what she wrote stays as it is
	equal(t, card.Comments[0].Author.Name, "Nobody")
	equal(t, card.Comments[1].Author.Name+" for "+card.Comments[1].Author.For, "Codex for Nobody")
	var lines []string
	for _, h := range slices.Backward(card.History) {
		lines = append(lines, h.Actor.Name+" "+h.Text)
	}
	equal(t, strings.Join(lines, "\n"), strings.Join([]string{
		"Sam added this card", "Sam assigned this card to Nobody", "Nobody commented", "Codex commented", "Sam deleted a comment by Codex for Nobody", "Codex commented", "Nobody left this card",
	}, "\n"))
	equal(t, must(f.s.Card(f.ctx, other.ID))(t).History[0].Text, "renamed this card from “for Linda”")
}

// A whole team goes, and nothing of another one.
func testDeleteTeam(t *testing.T, f *fixture) {
	mine := f.board(t)
	f.add(t, mine.Lists[0].ID, "stays")
	two := core.NewID()
	them := f.person(t, two, two, "Ann")
	bo := core.NewID()
	f.person(t, two, bo, "Bo")
	b := must(f.s.CreateBoard(them, boards.NewBoard{Name: "Theirs"}))(t).ID
	must(f.s.SetPerson(them, b, bo, core.Write))(t)
	lists := must(f.s.Board(them, b))(t).Lists
	c := must(f.s.CreateCard(them, lists[0].ID, boards.NewCard{Title: "gone", Assignee: "me"}))(t)
	must(f.s.CreateComment(them, c.ID, nil, "hi"))(t)
	ok(t, f.db.SetPicture(them, two, []byte("face")))
	ok(t, f.db.RemovePerson(them, bo, core.Now()))
	before := must(f.db.LastSeq(f.ctx, f.owner))(t)

	ok(t, f.db.DeleteTeam(f.ctx, two))
	fails(t, second(f.db.Person(f.ctx, two)), core.KindNotFound)
	fails(t, second(f.s.Board(them, b)), core.KindNotFound)
	equal(t, must(f.db.LastSeq(f.ctx, two))(t), 0)
	equal(t, must(f.db.TextSize(f.ctx, two, 200))(t), 0)
	events, _, err := f.db.Since(f.ctx, two, 0, 10, 1<<20)
	ok(t, err)
	equal(t, len(events), 0)
	f.person(t, two, bo, "Bo again") // even the ones removed before are gone, so their ID is free

	equal(t, must(f.db.LastSeq(f.ctx, f.owner))(t), before)
	equal(t, len(must(f.s.Board(f.ctx, mine.Board.ID))(t).Cards), 1)
}

// All of a board is there, in order, with what is archived at the end.
func testWhole(t *testing.T, f *fixture) {
	v := f.board(t)
	todo := v.Lists[0].ID
	a, b, c := f.add(t, todo, "a"), f.add(t, todo, "b"), f.add(t, todo, "c")
	must(f.s.MoveCard(f.ctx, a.ID, todo, boards.Placement{After: &c.ID}))(t)
	ok(t, f.s.ArchiveCard(f.ctx, b.ID))
	ok(t, f.s.ArchiveList(f.ctx, v.Lists[1].ID))
	for i := range 60 {
		text := strings.Repeat("x", i+1)
		must(f.s.UpdateCard(f.agentNo(i), c.ID, boards.CardPatch{Description: &text}))(t)
	}
	ok(t, f.s.ArchiveBoard(f.ctx, v.Board.ID))

	equal(t, must(f.s.Mine(f.ctx))(t)[0], v.Board.ID)
	w := must(f.s.Whole(f.ctx, v.Board.ID))(t)
	equal(t, len(w.Lists), 3)
	equal(t, w.Lists[2].ID, v.Lists[1].ID)
	if !slices.Equal(w.Lists[0].Cards, []core.ID{c.ID, a.ID, b.ID}) {
		t.Fatal(w.Lists[0].Cards)
	}
	card := must(f.s.WholeCard(f.ctx, c.ID))(t)
	equal(t, card.History[0].Text, "added this card")
	if len(card.History) < 60 {
		t.Fatalf("only %d lines of the history", len(card.History))
	}
	equal(t, card.History[len(card.History)-1].Previous, strings.Repeat("x", 59))

	stranger := f.person(t, f.owner, core.NewID(), "Eve")
	fails(t, second(f.s.Whole(stranger, v.Board.ID)), core.KindNotFound)
	fails(t, second(f.s.WholeCard(stranger, c.ID)), core.KindNotFound)
	equal(t, len(must(f.s.Mine(stranger))(t)), 0)
}

// agentNo is another agent each time, so that no two changes become one.
func (f *fixture) agentNo(i int) context.Context {
	return agent(f.ctx, "Bot "+strings.Repeat("i", i+1))
}
