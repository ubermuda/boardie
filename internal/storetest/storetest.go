// Package storetest holds the tests every database must pass. They run the
// modules' real services on top of it.
package storetest

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/live"
)

// DB is everything the server needs from a database for boards and live updates.
type DB interface {
	boards.Store
	core.Transactor
	core.Journal
	core.Feed
}

func Run(t *testing.T, open func(testing.TB) DB) {
	for name, fn := range map[string]func(*testing.T, *fixture){
		"boards":        testBoards,
		"codes":         testCodes,
		"card order":    testCardOrder,
		"list order":    testListOrder,
		"archive":       testArchive,
		"delete":        testDelete,
		"description":   testDescription,
		"checklists":    testChecklists,
		"comments":      testComments,
		"read only":     testReadOnly,
		"history pages": testHistoryPages,
		"owners":        testOwners,
		"rollback":      testRollback,
		"events":        testEvents,
		"activity":      testActivity,
		"seen":          testSeen,
		"live":          testLive,
		"concurrency":   testConcurrency,
		"busy":          testBusy,
		"validation":    testValidation,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			db := open(t)
			f := &fixture{db: db, s: boards.NewService(db, db, db), owner: core.NewID()}
			f.ctx = core.WithActor(t.Context(), core.Actor{OwnerID: f.owner, Name: "sam@example.com"})
			f.agent = core.WithActor(t.Context(), core.Actor{OwnerID: f.owner, AgentID: core.NewID(), Name: "Claude Code", Color: "rose"})
			fn(t, f)
		})
	}
}

type fixture struct {
	db         DB
	s          *boards.Service
	owner      core.ID
	ctx, agent context.Context
}

func must[T any](v T, err error) func(testing.TB) T {
	return func(t testing.TB) T {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
}

func ok(t testing.TB, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func fails(t testing.TB, err error, kind core.ErrorKind) {
	t.Helper()
	if core.KindOf(err) != kind {
		t.Fatalf("got error %v, want kind %d", err, kind)
	}
}

func equal[T comparable](t testing.TB, got, want T) {
	t.Helper()
	if got != want {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func (f *fixture) board(t testing.TB) boards.BoardView {
	t.Helper()
	b := must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Work"}))(t)
	return must(f.s.Board(f.ctx, b.ID))(t)
}

func (f *fixture) add(t testing.TB, list core.ID, title string) boards.Card {
	t.Helper()
	return must(f.s.CreateCard(f.ctx, list, boards.NewCard{Title: title}))(t)
}

func (f *fixture) titles(t testing.TB, board, list core.ID) string {
	t.Helper()
	var out []string
	for _, c := range must(f.s.Board(f.ctx, board))(t).Cards {
		if c.ListID == list {
			out = append(out, c.Title)
		}
	}
	return strings.Join(out, " ")
}

func (f *fixture) lists(t testing.TB, board core.ID) string {
	t.Helper()
	var out []string
	for _, l := range must(f.s.Board(f.ctx, board))(t).Lists {
		out = append(out, l.Name)
	}
	return strings.Join(out, ", ")
}

func testCodes(t *testing.T, f *fixture) {
	b := must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Home"}))(t)
	equal(t, b.Code, "HOME")
	equal(t, must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Home"}))(t).Code, "HOME2")
	list := must(f.s.Board(f.ctx, b.ID))(t).Lists[0].ID
	one, two := f.add(t, list, "one"), f.add(t, list, "two")
	equal(t, one.Code+" "+two.Code, "HOME-1 HOME-2")

	// The number of a deleted card is not used again.
	ok(t, f.s.ArchiveCard(f.ctx, "home-2"))
	equal(t, must(f.s.Card(f.ctx, "HOME-2"))(t).Card.ID, two.ID)
	equal(t, must(f.s.Archived(f.ctx, "card", time.Time{}, 0))(t)[0].Code, "HOME-2")
	ok(t, f.s.DeleteCard(f.ctx, "HOME-2"))
	equal(t, f.add(t, list, "three").Code, "HOME-3")
	fails(t, second(f.s.Card(f.ctx, "HOME-2")), core.KindNotFound)

	// Cards made at the same moment.
	const n = 40
	var wg sync.WaitGroup
	for range n {
		wg.Go(func() { f.s.CreateCard(f.agent, list, boards.NewCard{Title: "x"}) })
	}
	wg.Wait()
	got := map[string]bool{}
	for _, c := range must(f.s.Board(f.ctx, "HOME"))(t).Cards {
		got[c.Code] = true
	}
	equal(t, len(got), n+2)
	for i := 4; i < n+4; i++ {
		if c := fmt.Sprintf("HOME-%d", i); !got[c] {
			t.Fatalf("no %s in %v", c, got)
		}
	}

	// An earlier code still leads there, and is nobody else's.
	code := func(s string) boards.BoardPatch { return boards.BoardPatch{Code: &s} }
	equal(t, must(f.s.UpdateBoard(f.ctx, "HOME", code(" flat ")))(t).Code, "FLAT")
	for _, ref := range []core.ID{"HOME-1", "flat-1", one.ID} {
		equal(t, must(f.s.Card(f.ctx, ref))(t).Card.Code, "FLAT-1")
	}
	equal(t, must(f.s.Board(f.ctx, "home"))(t).Board.ID, b.ID)
	for _, taken := range []string{"HOME", "FLAT"} {
		fails(t, second(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Other", Code: taken})), core.KindConflict)
		fails(t, second(f.s.UpdateBoard(f.ctx, "HOME2", code(taken))), core.KindConflict)
	}
	equal(t, must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Home"}))(t).Code, "HOME3")
	equal(t, must(f.s.UpdateBoard(f.ctx, "FLAT", code("HOME")))(t).Code, "HOME")
	for _, bad := range []string{"", "H", "1ST", "ELEVENCHARS", "A-B", "É1"} {
		fails(t, second(f.s.UpdateBoard(f.ctx, b.ID, code(bad))), core.KindInvalid)
	}
	for _, bad := range []core.ID{"HOME-0", "HOME-", "HOME-1-2", "x", "HOME-99999999999"} {
		fails(t, second(f.s.Card(f.ctx, bad)), core.KindInvalid)
	}

	// Somebody else has their own codes.
	them := core.WithActor(t.Context(), core.Actor{OwnerID: core.NewID(), Name: "x"})
	fails(t, second(f.s.Card(them, "HOME-1")), core.KindNotFound)
	equal(t, must(f.s.CreateBoard(them, boards.NewBoard{Name: "Home"}))(t).Code, "HOME")

	// Deleting a board frees its codes.
	ok(t, f.s.ArchiveBoard(f.ctx, "HOME"))
	fails(t, second(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Other", Code: "FLAT"})), core.KindConflict)
	ok(t, f.s.DeleteBoard(f.ctx, "HOME"))
	must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Other", Code: "FLAT"}))(t)
}

func testBoards(t *testing.T, f *fixture) {
	b := f.board(t)
	equal(t, f.lists(t, b.Board.ID), "To do, Doing, Done")
	equal(t, b.Board.Color, "blue")
	f.add(t, b.Lists[1].ID, "a")

	name := "  Home \n renovation "
	got := must(f.s.UpdateBoard(f.ctx, b.Board.ID, boards.BoardPatch{Name: &name}))(t)
	equal(t, got.Name, "Home renovation")

	second := must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Two", Lists: []string{}}))(t)
	equal(t, second.Color, "plum")
	all := must(f.s.Boards(f.ctx))(t)
	equal(t, len(all), 2)
	if !slices.Equal(all[0].CardsPerList, []int{0, 1, 0}) || all[1].CardsPerList == nil || len(all[1].CardsPerList) != 0 {
		t.Fatalf("cards per list: %v and %v", all[0].CardsPerList, all[1].CardsPerList)
	}

	id := core.NewID()
	must(f.s.CreateBoard(f.ctx, boards.NewBoard{ID: &id, Name: "Chosen ID"}))(t)
	_, err := f.s.CreateBoard(f.ctx, boards.NewBoard{ID: &id, Name: "Again"})
	fails(t, err, core.KindConflict)
}

func testCardOrder(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, doing := b.Lists[0].ID, b.Lists[1].ID
	a, c := f.add(t, todo, "a"), f.add(t, todo, "c")
	d := f.add(t, todo, "d")
	must(f.s.CreateCard(f.ctx, todo, boards.NewCard{Title: "b", Placement: boards.Placement{After: &a.ID}}))(t)
	must(f.s.CreateCard(f.ctx, todo, boards.NewCard{Title: "0", Placement: boards.Placement{First: true}}))(t)
	equal(t, f.titles(t, b.Board.ID, todo), "0 a b c d")

	must(f.s.MoveCard(f.ctx, d.ID, todo, boards.Placement{First: true}))(t)
	equal(t, f.titles(t, b.Board.ID, todo), "d 0 a b c")
	must(f.s.MoveCard(f.ctx, d.ID, todo, boards.Placement{After: &a.ID}))(t)
	equal(t, f.titles(t, b.Board.ID, todo), "0 a d b c")
	must(f.s.MoveCard(f.ctx, a.ID, doing, boards.Placement{}))(t)
	must(f.s.MoveCard(f.ctx, c.ID, doing, boards.Placement{First: true}))(t)
	equal(t, f.titles(t, b.Board.ID, todo), "0 d b")
	equal(t, f.titles(t, b.Board.ID, doing), "c a")

	_, err := f.s.MoveCard(f.ctx, d.ID, doing, boards.Placement{After: &d.ID})
	ok(t, err)
	equal(t, f.titles(t, b.Board.ID, todo), "0 d b")
	other := f.board(t)
	_, err = f.s.MoveCard(f.ctx, a.ID, other.Lists[0].ID, boards.Placement{})
	fails(t, err, core.KindInvalid)
	x := f.add(t, other.Lists[0].ID, "x")
	_, err = f.s.MoveCard(f.ctx, a.ID, todo, boards.Placement{After: &x.ID})
	fails(t, err, core.KindInvalid)

	// Always inserting in the same place must keep working.
	for range 60 {
		must(f.s.CreateCard(f.ctx, todo, boards.NewCard{Title: "z", Placement: boards.Placement{After: &d.ID}}))(t)
	}
	equal(t, f.titles(t, b.Board.ID, todo), "0 d"+strings.Repeat(" z", 60)+" b")

	h := must(f.s.Card(f.ctx, a.ID))(t).History
	equal(t, h[0].Text, "moved this card to Doing")
	equal(t, len(h), 2) // moving inside a list isn't history
}

func testListOrder(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, done := b.Lists[0], b.Lists[2]
	must(f.s.MoveList(f.ctx, done.ID, boards.Placement{First: true}))(t)
	equal(t, f.lists(t, b.Board.ID), "Done, To do, Doing")
	must(f.s.MoveList(f.ctx, done.ID, boards.Placement{After: &todo.ID}))(t)
	equal(t, f.lists(t, b.Board.ID), "To do, Done, Doing")
	must(f.s.CreateList(f.ctx, b.Board.ID, boards.NewList{Name: "Later"}))(t)
	equal(t, f.lists(t, b.Board.ID), "To do, Done, Doing, Later")

	color, limit, shut := "amber", 3, true
	l := must(f.s.UpdateList(f.ctx, todo.ID, boards.ListPatch{Color: &color, CardLimit: &limit, Collapsed: &shut}))(t)
	if l.Color != color || l.CardLimit != limit || !l.Collapsed || l.Name != "To do" {
		t.Fatalf("list after update: %+v", l)
	}
	equal(t, must(f.s.Board(f.ctx, b.Board.ID))(t).Lists[0], l)
}

func testArchive(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, doing := b.Lists[0], b.Lists[1]
	a, c := f.add(t, todo.ID, "a"), f.add(t, todo.ID, "c")
	ok(t, f.s.ArchiveCard(f.ctx, a.ID))
	equal(t, f.titles(t, b.Board.ID, todo.ID), "c")
	title := "x"
	_, err := f.s.UpdateCard(f.ctx, a.ID, boards.CardPatch{Title: &title})
	fails(t, err, core.KindConflict)
	fails(t, f.s.ArchiveCard(f.ctx, a.ID), core.KindConflict)

	ok(t, f.s.ArchiveList(f.ctx, todo.ID))
	equal(t, f.lists(t, b.Board.ID), "Doing, Done")
	equal(t, len(must(f.s.Board(f.ctx, b.Board.ID))(t).Cards), 0)
	_, err = f.s.CreateCard(f.ctx, todo.ID, boards.NewCard{Title: "n"})
	fails(t, err, core.KindConflict)
	_, err = f.s.CreateComment(f.ctx, c.ID, nil, "hello")
	fails(t, err, core.KindConflict)

	items := must(f.s.Archived(f.ctx, "", time.Time{}, 0))(t)
	equal(t, len(items), 2)
	if items[0].Type != "list" || items[0].Count != 1 || items[1].ListName != "To do" || items[1].BoardName != "Work" {
		t.Fatalf("archive: %+v", items)
	}
	equal(t, len(must(f.s.Archived(f.ctx, "card", time.Time{}, 0))(t)), 1)
	equal(t, len(must(f.s.Archived(f.ctx, "", items[0].ArchivedAt, 0))(t)), 1)

	// Its list is archived, so the card comes back in the first one.
	ok(t, f.s.RestoreCard(f.ctx, a.ID))
	equal(t, f.titles(t, b.Board.ID, doing.ID), "a")
	ok(t, f.s.RestoreList(f.ctx, todo.ID))
	equal(t, f.lists(t, b.Board.ID), "Doing, Done, To do")
	equal(t, f.titles(t, b.Board.ID, todo.ID), "c")

	ok(t, f.s.ArchiveCard(f.ctx, c.ID))
	ok(t, f.s.ArchiveBoard(f.ctx, b.Board.ID))
	equal(t, len(must(f.s.Boards(f.ctx))(t)), 0)
	fails(t, f.s.RestoreCard(f.ctx, c.ID), core.KindConflict)
	ok(t, f.s.RestoreBoard(f.ctx, b.Board.ID))
	ok(t, f.s.RestoreCard(f.ctx, c.ID))
	equal(t, f.titles(t, b.Board.ID, todo.ID), "c")

	// A card can come back even when the board has no lists left.
	ok(t, f.s.ArchiveCard(f.ctx, c.ID))
	for _, l := range must(f.s.Board(f.ctx, b.Board.ID))(t).Lists {
		ok(t, f.s.ArchiveList(f.ctx, l.ID))
	}
	ok(t, f.s.RestoreCard(f.ctx, c.ID))
	equal(t, f.lists(t, b.Board.ID), "To do")
}

func testDelete(t *testing.T, f *fixture) {
	b := f.board(t)
	todo := b.Lists[0]
	a, c := f.add(t, todo.ID, "a"), f.add(t, todo.ID, "c")
	fails(t, f.s.DeleteCard(f.ctx, a.ID), core.KindConflict)
	fails(t, f.s.DeleteList(f.ctx, todo.ID), core.KindConflict)
	fails(t, f.s.DeleteBoard(f.ctx, b.Board.ID), core.KindConflict)
	ok(t, f.s.ArchiveCard(f.ctx, a.ID))
	ok(t, f.s.DeleteCard(f.ctx, a.ID))
	_, err := f.s.Card(f.ctx, a.ID)
	fails(t, err, core.KindNotFound)
	left := must(f.s.ExistingCards(f.ctx, []core.ID{a.ID, c.ID}))(t)
	if !slices.Equal(left, []core.ID{c.ID}) {
		t.Fatalf("cards left: %v", left)
	}
	ok(t, f.s.ArchiveList(f.ctx, todo.ID))
	ok(t, f.s.DeleteList(f.ctx, todo.ID))
	_, err = f.s.Card(f.ctx, c.ID)
	fails(t, err, core.KindNotFound)
	ok(t, f.s.ArchiveBoard(f.ctx, b.Board.ID))
	ok(t, f.s.DeleteBoard(f.ctx, b.Board.ID))
	equal(t, len(must(f.s.Archived(f.ctx, "", time.Time{}, 0))(t)), 0)
}

func testDescription(t *testing.T, f *fixture) {
	b := f.board(t)
	c := must(f.s.CreateCard(f.ctx, b.Lists[0].ID, boards.NewCard{Title: "a", Description: "one"}))(t)
	equal(t, c.HasDescription, true)
	two := "two"
	must(f.s.UpdateCard(f.agent, c.ID, boards.CardPatch{Description: &two}))(t)
	must(f.s.UpdateCard(f.agent, c.ID, boards.CardPatch{Description: &two}))(t) // no change, no history
	v := must(f.s.Card(f.ctx, c.ID))(t)
	equal(t, v.Description, "two")
	equal(t, len(v.History), 2)
	h := v.History[0]
	if h.Text != "changed the description" || !h.HasPrevious || !h.Actor.Automated || h.Actor.Name != "Claude Code" {
		t.Fatalf("history: %+v", h)
	}
	equal(t, must(f.s.PreviousDescription(f.ctx, h.ID))(t).Text, "one")
	fails(t, second(f.s.PreviousDescription(f.ctx, v.History[1].ID)), core.KindNotFound)
	must(f.s.RestoreDescription(f.ctx, h.ID))(t)
	v = must(f.s.Card(f.ctx, c.ID))(t)
	equal(t, v.Description, "one")
	equal(t, v.History[0].Text, "restored an earlier description")
	equal(t, must(f.s.PreviousDescription(f.ctx, v.History[0].ID))(t).Text, "two")
	none := ""
	equal(t, must(f.s.UpdateCard(f.ctx, c.ID, boards.CardPatch{Description: &none}))(t).HasDescription, false)
}

func second[T any](_ T, err error) error { return err }

func testChecklists(t *testing.T, f *fixture) {
	b := f.board(t)
	c := f.add(t, b.Lists[0].ID, "a")
	k := must(f.s.CreateChecklist(f.ctx, c.ID, nil, "Steps"))(t)
	other := must(f.s.CreateChecklist(f.ctx, c.ID, nil, "More"))(t)
	one := must(f.s.CreateItem(f.ctx, k.ID, nil, "one"))(t)
	two := must(f.s.CreateItem(f.ctx, k.ID, nil, "two"))(t)
	must(f.s.CreateItem(f.ctx, other.ID, nil, "three"))(t)
	yes := true
	must(f.s.UpdateItem(f.agent, one.ID, boards.ItemPatch{Done: &yes}))(t)
	v := must(f.s.Card(f.ctx, c.ID))(t)
	if v.Card.ItemsDone != 1 || v.Card.ItemsTotal != 3 || len(v.Checklists) != 2 || v.Checklists[0].Name != "Steps" {
		t.Fatalf("card: %+v", v)
	}
	equal(t, v.History[0].Text, "ticked “one”")
	ok(t, f.s.DeleteItem(f.ctx, two.ID))
	equal(t, must(f.s.RenameChecklist(f.ctx, k.ID, "Plan"))(t).Name, "Plan")
	ok(t, f.s.DeleteChecklist(f.ctx, k.ID))
	v = must(f.s.Card(f.ctx, c.ID))(t)
	if v.Card.ItemsDone != 0 || v.Card.ItemsTotal != 1 || len(v.Items) != 1 {
		t.Fatalf("card: %+v", v)
	}
}

func testReadOnly(t *testing.T, f *fixture) {
	v := f.board(t)
	c := f.add(t, v.Lists[0].ID, "Kept")
	ctx := core.WithActor(t.Context(), core.Actor{OwnerID: f.owner, AgentID: core.NewID(), Name: "Watcher", ReadOnly: true})
	must(f.s.Card(ctx, c.ID))(t)
	title := "Changed"
	fails(t, second(f.s.UpdateCard(ctx, c.ID, boards.CardPatch{Title: &title})), core.KindForbidden)
	fails(t, second(f.s.CheckCard(ctx, c.ID)), core.KindForbidden)
	fails(t, f.s.See(ctx, v.Board.ID, core.Seen{Through: 1}), core.KindForbidden)
	fails(t, f.s.ArchiveCard(ctx, c.ID), core.KindForbidden)
	equal(t, must(f.s.Card(ctx, c.ID))(t).Card.Title, "Kept")
}

func testComments(t *testing.T, f *fixture) {
	b := f.board(t)
	c := f.add(t, b.Lists[0].ID, "a")
	m := must(f.s.CreateComment(f.agent, c.ID, nil, " hello\nthere "))(t)
	equal(t, m.Text, "hello\nthere")
	must(f.s.CreateComment(f.ctx, c.ID, nil, "second"))(t)
	e := must(f.s.UpdateComment(f.ctx, m.ID, "changed"))(t)
	if e.EditedAt == nil || e.Author.Name != "Claude Code" || e.Author.Color != "rose" || e.Author.AgentID == nil {
		t.Fatalf("comment: %+v", e)
	}
	ok(t, f.s.DeleteComment(f.ctx, m.ID))
	v := must(f.s.Card(f.ctx, c.ID))(t)
	equal(t, v.Card.Comments, 1)
	equal(t, len(v.Comments), 1)
	equal(t, v.Comments[0].Author, core.ActorRef{Name: v.Comments[0].Author.Name})
	equal(t, v.History[0].Text, "deleted a comment by Claude Code")
	fails(t, second(f.s.CreateComment(f.ctx, c.ID, nil, " \n")), core.KindInvalid)
}

func testHistoryPages(t *testing.T, f *fixture) {
	b := f.board(t)
	c := f.add(t, b.Lists[0].ID, "a")
	for range boards.HistoryPage + 4 {
		must(f.s.CreateComment(f.ctx, c.ID, nil, "x"))(t)
	}
	first := must(f.s.Card(f.ctx, c.ID))(t).History
	equal(t, len(first), boards.HistoryPage)
	rest := must(f.s.History(f.ctx, c.ID, first[len(first)-1].ID))(t)
	equal(t, len(rest), 5)
	equal(t, rest[4].Text, "added this card")
}

func testOwners(t *testing.T, f *fixture) {
	b := f.board(t)
	c := f.add(t, b.Lists[0].ID, "a")
	k := must(f.s.CreateChecklist(f.ctx, c.ID, nil, "k"))(t)
	i := must(f.s.CreateItem(f.ctx, k.ID, nil, "i"))(t)
	m := must(f.s.CreateComment(f.ctx, c.ID, nil, "m"))(t)
	stranger := core.WithActor(t.Context(), core.Actor{OwnerID: core.NewID(), Name: "x"})
	name := "x"
	yes := true
	for what, err := range map[string]error{
		"board":      second(f.s.Board(stranger, b.Board.ID)),
		"archive":    f.s.ArchiveBoard(stranger, b.Board.ID),
		"delete":     f.s.DeleteBoard(stranger, b.Board.ID),
		"new list":   second(f.s.CreateList(stranger, b.Board.ID, boards.NewList{Name: "x"})),
		"list":       second(f.s.UpdateList(stranger, b.Lists[0].ID, boards.ListPatch{Name: &name})),
		"new card":   second(f.s.CreateCard(stranger, b.Lists[0].ID, boards.NewCard{Title: "x"})),
		"card":       second(f.s.Card(stranger, c.ID)),
		"move":       second(f.s.MoveCard(stranger, c.ID, b.Lists[1].ID, boards.Placement{})),
		"checklist":  second(f.s.RenameChecklist(stranger, k.ID, "x")),
		"item":       second(f.s.UpdateItem(stranger, i.ID, boards.ItemPatch{Done: &yes})),
		"comment":    second(f.s.UpdateComment(stranger, m.ID, "x")),
		"history":    second(f.s.History(stranger, c.ID, "")),
		"unknown ID": second(f.s.Card(f.ctx, core.NewID())),
	} {
		if core.KindOf(err) != core.KindNotFound {
			t.Errorf("%s: got %v, want not found", what, err)
		}
	}
	equal(t, len(must(f.s.Boards(stranger))(t)), 0)
	fails(t, second(f.s.Boards(context.Background())), core.KindUnauthorized)
	fails(t, f.s.ArchiveCard(context.Background(), c.ID), core.KindUnauthorized)
}

func testRollback(t *testing.T, f *fixture) {
	b := f.board(t)
	before := must(f.db.LastSeq(f.ctx, f.owner))(t)
	stop := core.Invalid("stop")
	err := f.db.InTx(f.ctx, func(ctx context.Context) error {
		must(f.s.CreateCard(ctx, b.Lists[0].ID, boards.NewCard{Title: "gone"}))(t)
		return stop
	})
	equal(t, err, stop)
	equal(t, f.titles(t, b.Board.ID, b.Lists[0].ID), "")
	equal(t, must(f.db.LastSeq(f.ctx, f.owner))(t), before)
}

func testEvents(t *testing.T, f *fixture) {
	b := f.board(t)
	ctx, receipt := core.WithReceipt(f.agent)
	c := must(f.s.CreateCard(ctx, b.Lists[0].ID, boards.NewCard{Title: "a"}))(t)
	equal(t, receipt.Seq(), b.Seq+1)
	events, complete, err := f.db.Since(f.ctx, f.owner, b.Seq, 10)
	ok(t, err)
	equal(t, complete, true)
	equal(t, len(events), 1)
	e := events[0]
	if e.Type != "card.created" || e.Seq != b.Seq+1 || e.CardID != c.ID || e.BoardID != b.Board.ID || !e.Actor.Automated || len(e.Changes) != 2 || e.Changes[0].Kind != "card" {
		t.Fatalf("event: %+v", e)
	}
	ok(t, f.db.Prune(f.ctx, time.Now().Add(time.Hour)))
	_, complete, err = f.db.Since(f.ctx, f.owner, 0, 10)
	ok(t, err)
	equal(t, complete, false)
	_, complete, err = f.db.Since(f.ctx, f.owner, e.Seq, 10)
	ok(t, err)
	equal(t, complete, true)
}

func testActivity(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, doing := b.Lists[0].ID, b.Lists[1].ID
	other := f.board(t)
	f.add(t, other.Lists[0].ID, "elsewhere")
	start := must(f.db.LastSeq(f.ctx, f.owner))(t)

	ctx := core.WithClient(f.agent, "me")
	c := must(f.s.CreateCard(ctx, todo, boards.NewCard{Title: "a"}))(t)
	must(f.s.MoveCard(f.agent, c.ID, todo, boards.Placement{First: true}))(t) // the same list isn't worth telling
	must(f.s.MoveCard(f.agent, c.ID, doing, boards.Placement{}))(t)
	title, text, yes, name := "b", "text", true, "Now"
	must(f.s.UpdateCard(f.agent, c.ID, boards.CardPatch{Title: &title, Description: &text}))(t)
	must(f.s.UpdateList(f.agent, doing, boards.ListPatch{Collapsed: &yes}))(t) // nor is this
	must(f.s.UpdateList(f.agent, doing, boards.ListPatch{Name: &name}))(t)
	ok(t, f.s.ArchiveCard(f.agent, c.ID))
	ok(t, f.s.DeleteCard(f.agent, c.ID))
	ok(t, f.s.ArchiveList(f.agent, todo))
	ok(t, f.s.DeleteList(f.agent, todo))

	v := must(f.s.Activity(f.ctx, b.Board.ID, start))(t)
	equal(t, v.Seq, must(f.db.LastSeq(f.ctx, f.owner))(t))
	var got []string
	for _, e := range v.Events {
		got = append(got, strings.TrimSpace(e.Title+" "+strings.Join(e.Did, ", ")))
		equal(t, len(e.Changes), 0)
		if e.CardID != "" {
			equal(t, e.Code, c.Code)
		}
	}
	for i, want := range []core.ID{todo, doing, doing, doing, doing, doing, todo, todo} {
		equal(t, v.Events[i].ListID, want)
	}
	equal(t, strings.Join(got, "\n"), strings.Join([]string{
		"a added this card", "a moved this card to Doing", "b renamed this card from “a”, added a description",
		"renamed the list Doing to Now", "b archived this card", "b deleted this card",
		"archived the list To do", "deleted the list To do",
	}, "\n"))
	equal(t, v.Events[0].Client, "me")
	equal(t, v.Events[1].Client, "")
	equal(t, len(must(f.s.Activity(f.ctx, b.Board.ID, v.Seq))(t).Events), 0)
	if _, err := f.s.Activity(f.ctx, core.NewID(), 0); core.KindOf(err) != core.KindNotFound {
		t.Fatal(err)
	}
}

func testSeen(t *testing.T, f *fixture) {
	b, other := f.board(t), f.board(t)
	list := b.Lists[0].ID
	unseen := func(want ...string) []core.Event {
		t.Helper()
		v := must(f.s.Unseen(f.ctx, b.Board.ID))(t)
		equal(t, v.Seq, must(f.db.LastSeq(f.ctx, f.owner))(t))
		got := []string{}
		for _, e := range v.Events {
			got = append(got, e.Title)
			equal(t, len(e.Changes), 0)
		}
		equal(t, strings.Join(got, " "), strings.Join(want, " "))
		return v.Events
	}
	unseen()
	f.add(t, list, "mine") // what the person did isn't told
	for _, title := range []string{"a", "b", "c"} {
		must(f.s.CreateCard(f.agent, list, boards.NewCard{Title: title}))(t)
	}
	must(f.s.CreateCard(f.agent, other.Lists[0].ID, boards.NewCard{Title: "elsewhere"}))(t)
	es := unseen("a", "b", "c")

	seq := func() int64 { return must(f.db.LastSeq(f.ctx, f.owner))(t) }
	before := seq()
	ok(t, f.s.See(f.ctx, b.Board.ID, core.Seen{After: es[0].Seq, Through: es[1].Seq}))
	unseen("a", "c")
	equal(t, seq(), before+1)
	last, _, err := f.db.Since(f.ctx, f.owner, before, 10)
	ok(t, err)
	equal(t, last[0].Type, "activity.seen")
	equal(t, *last[0].Seen, core.Seen{After: es[0].Seq, Through: es[1].Seq})
	ok(t, f.s.See(f.ctx, b.Board.ID, core.Seen{After: es[0].Seq, Through: es[1].Seq}))
	equal(t, seq(), before+1) // nothing new was seen

	ok(t, f.s.See(f.ctx, b.Board.ID, core.Seen{Through: before}))
	unseen()
	equal(t, len(must(f.s.Unseen(f.ctx, other.Board.ID))(t).Events), 1)

	card := must(f.s.CreateCard(f.agent, list, boards.NewCard{Title: "d"}))(t).ID
	m := must(f.s.CreateComment(f.agent, card, nil, "**Done** by\n\nnoon"))(t).ID
	must(f.s.UpdateComment(f.agent, m, "Done by one"))(t)
	ok(t, f.s.DeleteComment(f.agent, m))
	for _, text := range []string{"Water it", "Water it\n\nTwice a day", "Water it"} {
		must(f.s.UpdateCard(f.agent, card, boards.CardPatch{Description: &text}))(t)
	}
	es = unseen("d", "d", "d", "d", "d", "d", "d")
	for i, want := range []string{"", "Done by noon", "Done by one", "", "Water it", "Twice a day", ""} {
		equal(t, es[i].Excerpt, want)
		equal(t, es[i].Comment == m, i >= 1 && i <= 3)
	}
	if err := f.s.See(f.ctx, core.NewID(), core.Seen{Through: 1}); core.KindOf(err) != core.KindNotFound {
		t.Fatal(err)
	}
}

func testLive(t *testing.T, f *fixture) {
	b := f.board(t)
	hub := live.NewHub(f.db, f.db)
	handled := make(chan string, 100)
	hub.On(func(_ context.Context, _ core.ID, e core.Event) { handled <- e.Type })
	go hub.Run(t.Context())

	// An old reader catches up from the database, then waits for what is next.
	events, complete, err := hub.Next(f.ctx, f.owner, 0)
	ok(t, err)
	equal(t, complete, true)
	equal(t, events[len(events)-1].Seq, b.Seq)

	ctx, cancel := context.WithTimeout(f.ctx, 10*time.Second)
	defer cancel()
	got := make(chan core.Event, 1)
	go func() {
		events, _, err := hub.Next(ctx, f.owner, b.Seq)
		if err == nil {
			got <- events[0]
		}
		close(got)
	}()
	// The feed may still be connecting, so keep changing things until it answers.
	for i := 0; ; i++ {
		f.add(t, b.Lists[0].ID, "a")
		select {
		case e, open := <-got:
			if !open {
				t.Fatal("no event arrived")
			}
			equal(t, e.Seq, b.Seq+1)
			equal(t, <-handled, "card.created")
			return
		case <-time.After(20 * time.Millisecond):
		}
	}
}

func testConcurrency(t *testing.T, f *fixture) {
	b := f.board(t)
	var wg sync.WaitGroup
	for i := range 8 {
		wg.Go(func() {
			ctx := f.ctx
			if i%2 == 0 {
				ctx = f.agent
			}
			for range 10 {
				c, err := f.s.CreateCard(ctx, b.Lists[0].ID, boards.NewCard{Title: "a", Placement: boards.Placement{First: i%3 == 0}})
				if err == nil {
					_, err = f.s.MoveCard(ctx, c.ID, b.Lists[1].ID, boards.Placement{First: true})
				}
				if err != nil {
					t.Error(err)
				}
			}
		})
	}
	wg.Wait()
	v := must(f.s.Board(f.ctx, b.Board.ID))(t)
	seen := map[string]bool{}
	for _, c := range v.Cards {
		if seen[c.Position] {
			t.Fatalf("two cards share position %q", c.Position)
		}
		seen[c.Position] = true
	}
	equal(t, len(v.Cards), 80)
	events, complete, err := f.db.Since(f.ctx, f.owner, b.Seq, 1000)
	ok(t, err)
	equal(t, complete, true)
	for i, e := range events {
		equal(t, e.Seq, b.Seq+int64(i)+1)
	}
	equal(t, len(events), 160)
}

// testBusy opens a board while many changes wait for one that is slow.
func testBusy(t *testing.T, f *fixture) {
	v := f.board(t)
	started, finish := make(chan struct{}), make(chan struct{})
	var wg sync.WaitGroup
	wg.Go(func() {
		ok(t, f.db.InTx(f.ctx, func(ctx context.Context) error {
			if err := f.db.Lock(ctx, f.owner); err != nil {
				return err
			}
			close(started)
			<-finish
			return nil
		}))
	})
	<-started
	for range 30 {
		wg.Go(func() { must(f.s.CreateCard(f.agent, v.Lists[0].ID, boards.NewCard{Title: "Waiting"}))(t) })
	}
	time.Sleep(100 * time.Millisecond) // until they all wait
	ctx, cancel := context.WithTimeout(f.ctx, 5*time.Second)
	_, err := f.s.Board(ctx, v.Board.ID)
	cancel()
	close(finish)
	wg.Wait()
	if err != nil {
		t.Fatalf("a board doesn’t open while changes wait: %v", err)
	}
	equal(t, len(must(f.s.Board(f.ctx, v.Board.ID))(t).Cards), 30)
}

func testValidation(t *testing.T, f *fixture) {
	b := f.board(t)
	list := b.Lists[0].ID
	pink, minus := "pink", -1
	bad := core.ID("nope")
	for what, err := range map[string]error{
		"empty title": second(f.s.CreateCard(f.ctx, list, boards.NewCard{Title: "  "})),
		"long title":  second(f.s.CreateCard(f.ctx, list, boards.NewCard{Title: strings.Repeat("é", 501)})),
		"null byte":   second(f.s.CreateCard(f.ctx, list, boards.NewCard{Title: "a", Description: "a\x00"})),
		"bad ID":      second(f.s.CreateCard(f.ctx, list, boards.NewCard{ID: &bad, Title: "a"})),
		"board color": second(f.s.UpdateBoard(f.ctx, b.Board.ID, boards.BoardPatch{Color: &pink})),
		"list color":  second(f.s.UpdateList(f.ctx, list, boards.ListPatch{Color: &pink})),
		"limit":       second(f.s.UpdateList(f.ctx, list, boards.ListPatch{CardLimit: &minus})),
		"kind":        second(f.s.Archived(f.ctx, "file", time.Time{}, 0)),
	} {
		if core.KindOf(err) != core.KindInvalid {
			t.Errorf("%s: got %v, want invalid", what, err)
		}
	}
	must(f.s.CreateCard(f.ctx, list, boards.NewCard{Title: strings.Repeat("é", 500)}))(t)
}
