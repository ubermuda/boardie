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
	"unicode/utf8"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/beta"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/limits"
	"github.com/ubermuda/boardie/internal/live"
)

// DB is everything the server needs from a database for boards and live updates.
type DB interface {
	boards.Store
	access.Store
	core.Transactor
	core.Journal
	core.Feed
	limits.Store
	beta.Store
	attachments.Store
}

func Run(t *testing.T, open func(testing.TB) DB) {
	for name, fn := range map[string]func(*testing.T, *fixture){
		"boards":        testBoards,
		"board order":   testBoardOrder,
		"seats":         testSeats,
		"waiting list":  testWaiting,
		"invites":       testInvites,
		"paused teams":  testPausedTeams,
		"codes":         testCodes,
		"card order":    testCardOrder,
		"list order":    testListOrder,
		"last cards":    testLastCards,
		"archive":       testArchive,
		"delete":        testDelete,
		"description":   testDescription,
		"descriptions":  testKeptDescriptions,
		"text sizes":    testTextSizes,
		"checklists":    testChecklists,
		"full list":     testFullChecklist,
		"links":         testLinks,
		"comments":      testComments,
		"forgotten":     testForgotten,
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
		"part":          testPart,
		"capitals":      testCapitals,
		"find":          testFind,
		"assigned":      testAssigned,
		"batch":         testBatch,
		"roles":         testRoles,
		"sharing":       testSharing,
		"people":        testPeople,
		"teams":         testTeams,
		"team sizes":    testTeamSizes,
		"depart":        testDepart,
		"delete team":   testDeleteTeam,
		"whole board":   testWhole,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			db := open(t)
			f := &fixture{db: db, s: boards.NewService(db, db, db, live.NewSigns()), owner: core.NewID()}
			f.ctx = f.person(t, f.owner, f.owner, "Sam")
			f.agent = agent(f.ctx, "Claude Code")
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

// person adds somebody to the install that owner owns, and returns a context with them.
func (f *fixture) person(t testing.TB, owner, id core.ID, name string) context.Context {
	t.Helper()
	p := access.Person{PersonRef: core.PersonRef{ID: id, Name: name, Color: "blue"}, OwnerID: owner, Named: true, CreatedAt: core.Now()}
	ok(t, f.db.InsertPerson(t.Context(), p, nil))
	return core.WithActor(t.Context(), p.Actor())
}

// agent is one of somebody's.
func agent(whose context.Context, name string) context.Context {
	a, _ := core.ActorFrom(whose)
	a.AgentID, a.Name, a.Color = core.NewID(), name, "rose"
	return core.WithActor(whose, a)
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

	// Another install has its own codes.
	id := core.NewID()
	them := f.person(t, id, id, "x")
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
	equal(t, fmt.Sprint(b.Lists[0].ShowLast, b.Lists[1].ShowLast, b.Lists[2].ShowLast), "0 0 20")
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

func testBoardOrder(t *testing.T, f *fixture) {
	add := func(name string) core.ID {
		return must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: name}))(t).ID
	}
	order := func(ctx context.Context) string {
		var names []string
		for _, b := range must(f.s.Boards(ctx))(t) {
			names = append(names, b.Name)
		}
		return strings.Join(names, " ")
	}
	a, b, c := add("a"), add("b"), add("c")
	linda := f.person(t, f.owner, core.NewID(), "Linda")
	her := must(core.ActorFrom(linda))(t).PersonID
	for _, id := range []core.ID{a, b, c} {
		must(f.s.SetPerson(f.ctx, id, her, core.Read))(t)
	}
	equal(t, order(f.ctx), "a b c")

	ok(t, f.s.MoveBoard(f.ctx, c, boards.Placement{First: true}))
	equal(t, order(f.ctx), "c a b")
	events, _, err := f.db.Since(f.ctx, f.owner, must(f.db.LastSeq(f.ctx, f.owner))(t)-1, 1, 1<<20)
	ok(t, err)
	me := must(core.ActorFrom(f.ctx))(t).PersonID
	equal(t, fmt.Sprint(events[0].Type, len(events[0].Changes), len(events[0].Did), events[0].For(me, nil), events[0].For(her, nil)), "boards.sorted3 0 true false")

	// Everyone has their own, also of boards they can only look at.
	equal(t, order(linda), "a b c")
	ok(t, f.s.MoveBoard(linda, a, boards.Placement{After: &b}))
	equal(t, order(linda), "b a c")
	equal(t, order(f.ctx), "c a b")

	ok(t, f.s.MoveBoard(f.ctx, c, boards.Placement{}))
	equal(t, order(f.ctx), "a b c")
	ok(t, f.s.MoveBoard(f.ctx, b, boards.Placement{First: true}))
	d := add("d") // a new one is last
	equal(t, order(f.ctx), "b a c d")
	must(f.s.SetPerson(f.ctx, b, her, core.Admin))(t)
	equal(t, order(linda), "b a c")

	seq := must(f.db.LastSeq(f.ctx, f.owner))(t)
	ok(t, f.s.MoveBoard(f.ctx, a, boards.Placement{After: &a}))
	ok(t, f.s.MoveBoard(f.ctx, a, boards.Placement{After: &b}))
	equal(t, must(f.db.LastSeq(f.ctx, f.owner))(t), seq) // nothing changed

	fails(t, f.s.MoveBoard(f.ctx, a, boards.Placement{After: &b, First: true}), core.KindInvalid)
	fails(t, f.s.MoveBoard(linda, d, boards.Placement{First: true}), core.KindNotFound)
	fails(t, f.s.MoveBoard(linda, a, boards.Placement{After: &d}), core.KindInvalid)

	// It comes back from the archive where it was.
	ok(t, f.s.ArchiveBoard(f.ctx, a))
	equal(t, order(f.ctx), "b c d")
	fails(t, f.s.MoveBoard(f.ctx, a, boards.Placement{First: true}), core.KindConflict)
	ok(t, f.s.RestoreBoard(f.ctx, a))
	equal(t, order(f.ctx), "b a c d")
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

	color, limit, last, shut := "amber", 3, 7, true
	l := must(f.s.UpdateList(f.ctx, todo.ID, boards.ListPatch{Color: &color, CardLimit: &limit, ShowLast: &last, ShowDays: &shut, Done: &shut, Collapsed: &shut}))(t)
	if l.Color != color || l.CardLimit != limit || l.ShowLast != last || !l.ShowDays || !l.Done || !l.Collapsed || l.Name != "To do" {
		t.Fatalf("list after update: %+v", l)
	}
	equal(t, must(f.s.Board(f.ctx, b.Board.ID))(t).Lists[0], l)
}

func testLastCards(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, done := b.Lists[0].ID, must(f.s.CreateList(f.ctx, b.Board.ID, boards.NewList{Name: "Finished", ShowLast: 2}))(t)
	equal(t, done.ShowLast, 2)
	// What the list shows, and how many cards it leaves out.
	shown := func(want string, older int) string {
		t.Helper()
		v := must(f.s.BoardPart(f.ctx, b.Board.ID, boards.Part{Recent: true, Descriptions: true}))(t)
		var got []string
		for _, c := range v.Cards {
			if c.ListID == done.ID {
				got = append(got, c.Title)
			}
		}
		equal(t, strings.Join(got, " "), want)
		if older == 0 {
			equal(t, len(v.Older), 0)
			return ""
		}
		equal(t, len(v.Older), 1)
		equal(t, v.Older[0].ListID, done.ID)
		equal(t, v.Older[0].Count, older)
		equal(t, len(v.Descriptions), strings.Count(want, "D")) // the only card that has one
		return v.Older[0].From
	}
	page := func(from string) (string, *boards.Older) {
		t.Helper()
		v := must(f.s.LatestCards(f.ctx, done.ID, from))(t)
		var got []string
		for _, c := range v.Cards {
			got = append(got, c.Title)
		}
		return strings.Join(got, " "), v.Older
	}
	pause := func() { time.Sleep(2 * time.Millisecond) } // so that no two come in at once
	var all []boards.Card
	for _, title := range []string{"a", "b", "c", "d"} {
		all = append(all, f.add(t, todo, title))
		pause()
	}
	a, d := all[0], all[3]
	equal(t, a.InListSince, a.CreatedAt)
	for _, i := range []int{3, 2, 1, 0} { // the last card made is the first one done
		must(f.s.MoveCard(f.ctx, all[i].ID, done.ID, boards.Placement{}))(t)
		pause()
	}
	shown("b a", 2)

	// Neither a new place in the list nor another change brings an older card back.
	title, text := "D", "What it is about"
	must(f.s.MoveCard(f.ctx, d.ID, done.ID, boards.Placement{First: true}))(t)
	must(f.s.UpdateCard(f.ctx, d.ID, boards.CardPatch{Title: &title, Description: &text}))(t)
	got, older := page(shown("b a", 2))
	equal(t, got, "c D")
	equal(t, older, nil)
	got, _ = page("")
	equal(t, got, "a b c D")
	equal(t, len(must(f.s.Board(f.ctx, b.Board.ID))(t).Cards), 4)
	equal(t, len(must(f.s.BoardPart(f.ctx, b.Board.ID, boards.Part{Recent: true, Lists: []string{"Finished"}}))(t).Cards), 4)
	_, err := f.s.LatestCards(f.ctx, done.ID, "yesterday")
	fails(t, err, core.KindInvalid)
	ok(t, f.s.ArchiveCard(f.ctx, d.ID))
	pause()
	ok(t, f.s.RestoreCard(f.ctx, d.ID))
	shown("a D", 2)

	// By days, and more than a page of cards that came in at the same time.
	last, days := 7, true
	must(f.s.UpdateList(f.ctx, done.ID, boards.ListPatch{ShowLast: &last, ShowDays: &days}))(t)
	shown("c b a D", 0)
	long := core.Now().AddDate(0, 0, -8)
	for i := range boards.LatestPage + 50 {
		c := f.add(t, done.ID, fmt.Sprint(i))
		c.InListSince = long
		ok(t, f.db.UpdateCard(f.ctx, c))
	}
	first, older := page(shown("c b a D", boards.LatestPage+50))
	equal(t, older.Count, 50)
	second, end := page(older.From)
	equal(t, end, nil)
	equal(t, len(strings.Fields(first)), boards.LatestPage)
	equal(t, strings.Fields(first)[99]+" "+strings.Fields(second)[0]+" "+strings.Fields(second)[49], "50 49 0")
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
	if items[0].Type != "list" || items[0].Count != 1 || items[0].Earlier != 1 || !slices.Equal(items[0].EarlierNames, []string{"a"}) || items[1].Earlier != 0 || items[1].ListName != "To do" || items[1].BoardName != "Work" {
		t.Fatalf("archive: %+v", items)
	}
	equal(t, len(must(f.s.Archived(f.ctx, "card", time.Time{}, 0))(t)), 1)
	equal(t, len(must(f.s.Archived(f.ctx, "", items[0].ArchivedAt, 0))(t)), 1)

	// Its list is archived, so the card comes back in the first one.
	ok(t, f.s.RestoreCard(f.ctx, a.ID))
	equal(t, f.titles(t, b.Board.ID, doing.ID), "a")
	equal(t, must(f.s.Archived(f.ctx, "list", time.Time{}, 0))(t)[0].Earlier, 0)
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

func testTextSizes(t *testing.T, f *fixture) {
	b := f.board(t)
	list := b.Lists[0].ID
	size := func(texts, comments, card int64, c core.ID) {
		t.Helper()
		equal(t, must(f.db.DescriptionsSize(f.ctx, list))(t), texts)
		equal(t, must(f.db.ListCommentsSize(f.ctx, list))(t), comments)
		equal(t, must(f.db.CommentsSize(f.ctx, c))(t), card)
	}
	c, old := f.add(t, list, "a"), f.add(t, list, "archived")
	size(0, 0, 0, c.ID)
	for _, id := range []core.ID{c.ID, old.ID} {
		text := "héé" // in bytes
		must(f.s.UpdateCard(f.ctx, id, boards.CardPatch{Description: &text}))(t)
		must(f.s.CreateComment(f.ctx, id, nil, "é"))(t)
		must(f.s.CreateComment(f.ctx, id, nil, "abc"))(t)
	}
	size(10, 10, 5, c.ID)
	if err := f.s.ArchiveCard(f.ctx, old.ID); err != nil {
		t.Fatal(err)
	}
	size(5, 5, 5, c.ID)
	size(5, 5, 5, old.ID)
}

func testKeptDescriptions(t *testing.T, f *fixture) {
	b := f.board(t)
	c, other := f.add(t, b.Lists[0].ID, "a"), f.add(t, b.Lists[0].ID, "other")
	write := func(c boards.Card, text string) {
		must(f.s.UpdateCard(f.agent, c.ID, boards.CardPatch{Description: &text}))(t)
	}
	for _, s := range []string{"one", "two"} {
		write(other, s)
	}
	const more = 3
	for i := range boards.KeptDescriptions + 1 + more {
		write(c, fmt.Sprint("version ", i))
	}
	must(f.s.CreateComment(f.ctx, c.ID, nil, "x"))(t)
	var all []boards.HistoryEntry
	for before := core.ID(""); ; before = all[len(all)-1].ID {
		page := must(f.s.History(f.ctx, c.ID, before))(t)
		if all = append(all, page...); len(page) < boards.HistoryPage {
			break
		}
	}
	// Added, described, changed as often as above, and commented.
	equal(t, len(all), boards.KeptDescriptions+more+3)
	kept := 0
	for i, h := range all {
		if h.Text != "changed the description" {
			equal(t, h.HasPrevious, false)
			continue
		}
		if h.HasPrevious {
			equal(t, must(f.s.PreviousDescription(f.ctx, h.ID))(t).Text, fmt.Sprint("version ", boards.KeptDescriptions+more-i))
			kept++
			continue
		}
		equal(t, kept, boards.KeptDescriptions) // only the oldest are gone
		fails(t, second(f.s.PreviousDescription(f.ctx, h.ID)), core.KindNotFound)
	}
	equal(t, kept, boards.KeptDescriptions)
	equal(t, must(f.s.Card(f.ctx, c.ID))(t).Description, fmt.Sprint("version ", boards.KeptDescriptions+more))
	h := must(f.s.Card(f.ctx, other.ID))(t).History
	equal(t, must(f.s.PreviousDescription(f.ctx, h[0].ID))(t).Text, "one")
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

func testFullChecklist(t *testing.T, f *fixture) {
	c := f.add(t, f.board(t).Lists[0].ID, "a")
	seq := must(f.db.LastSeq(f.ctx, f.owner))(t)
	// All or nothing.
	for _, items := range [][]string{{"one", strings.Repeat("x", 1001)}, {"one", " ", "three"}} {
		_, _, err := f.s.CreateFullChecklist(f.agent, c.ID, "Steps", items)
		fails(t, err, core.KindInvalid)
		if !strings.HasPrefix(err.Error(), "Item 2: ") {
			t.Fatal(err)
		}
	}
	equal(t, must(f.db.LastSeq(f.ctx, f.owner))(t), seq)
	v := must(f.s.Card(f.ctx, c.ID))(t)
	equal(t, len(v.Checklists)+len(v.Items)+v.Card.ItemsTotal, 0)

	_, _, err := f.s.CreateFullChecklist(f.agent, c.ID, "Steps", make([]string, 101))
	fails(t, err, core.KindInvalid)

	k, items, err := f.s.CreateFullChecklist(f.agent, core.ID(c.Code), "Steps", []string{"one", "two"})
	ok(t, err)
	v = must(f.s.Card(f.ctx, c.ID))(t)
	if len(v.Checklists) != 1 || v.Checklists[0] != k || !slices.Equal(v.Items, items) || v.Card.ItemsTotal != 2 || items[1].Text != "two" {
		t.Fatalf("card: %+v", v)
	}
	equal(t, must(f.db.LastSeq(f.ctx, f.owner))(t), seq+3) // still one event for each
	_, items, err = f.s.CreateFullChecklist(f.agent, c.ID, "Empty", nil)
	ok(t, err)
	equal(t, len(items), 0)
}

func testReadOnly(t *testing.T, f *fixture) {
	v := f.board(t)
	c := f.add(t, v.Lists[0].ID, "Kept")
	a, _ := core.ActorFrom(f.agent)
	a.ReadOnly = true
	ctx := core.WithActor(t.Context(), a)
	equal(t, must(f.s.Board(ctx, v.Board.ID))(t).Role, core.Read)
	equal(t, must(f.s.Boards(ctx))(t)[0].Role, core.Read)
	must(f.s.Card(ctx, c.ID))(t)
	title := "Changed"
	fails(t, second(f.s.UpdateCard(ctx, c.ID, boards.CardPatch{Title: &title})), core.KindForbidden)
	fails(t, second(f.s.CheckCard(ctx, c.ID)), core.KindForbidden)
	fails(t, f.s.See(ctx, v.Board.ID, core.Seen{Through: 1}), core.KindForbidden)
	fails(t, f.s.ArchiveCard(ctx, c.ID), core.KindForbidden)
	equal(t, must(f.s.Card(ctx, c.ID))(t).Card.Title, "Kept")
}

// titles is what the pages of a test are called.
type titles map[string]string

func (p titles) Title(_ context.Context, address string) string { return p[address] }

func testLinks(t *testing.T, f *fixture) {
	b := f.board(t)
	c := f.add(t, b.Lists[0].ID, "a")
	f.s.Titles = titles{"https://example.com/pull/1": " Fix  the login\n", "https://example.com/long": strings.Repeat("é", 300)}
	defer func() { f.s.Titles = nil }()
	link := func(address, name string) boards.Link {
		t.Helper()
		return must(f.s.CreateLink(f.agent, c.ID, nil, address, name))(t)
	}
	equal(t, link("https://example.com/pull/1", " ").Name, "Fix the login")
	equal(t, link("https://example.com/pull/1#files", " My  name ").Name, "My name")
	equal(t, link("https://www.example.com/other", "").Name, "example.com")
	equal(t, utf8.RuneCountInString(link("https://example.com/long", "").Name), 200)
	last := link("codex://threads/0198c0de-0000-7000-8000-000000000000", "")
	equal(t, last.Name, "Discussion in ChatGPT")
	v := must(f.s.Card(f.ctx, c.ID))(t)
	equal(t, len(v.Links), 5)
	equal(t, v.Links[0].ID, last.ID)
	equal(t, v.Links[4].URL, "https://example.com/pull/1")
	equal(t, v.History[0].Text, "added the link “Discussion in ChatGPT”")
	equal(t, must(f.s.LinkTitle(f.ctx, core.ID(c.Code), "https://example.com/pull/1"))(t), "Fix the login")
	equal(t, must(f.s.LinkTitle(f.ctx, c.ID, "https://example.com/other"))(t), "")
	fails(t, second(f.s.LinkTitle(f.ctx, c.ID, "file:///etc/passwd")), core.KindInvalid)

	fails(t, second(f.s.CreateLink(f.ctx, c.ID, nil, "https://example.com/pull/1", "Again")), core.KindConflict)
	fails(t, second(f.s.CreateLink(f.ctx, c.ID, &last.ID, "https://example.com/new", "Again")), core.KindConflict)
	fails(t, second(f.s.CreateLink(f.ctx, c.ID, nil, "javascript:alert(1)", "x")), core.KindInvalid)
	fails(t, second(f.s.CreateLink(f.ctx, c.ID, nil, "https://example.com/new", strings.Repeat("x", 201))), core.KindInvalid)

	ok(t, f.s.DeleteLink(f.ctx, last.ID))
	fails(t, f.s.DeleteLink(f.ctx, last.ID), core.KindNotFound)
	v = must(f.s.Card(f.ctx, c.ID))(t)
	equal(t, len(v.Links), 4)
	equal(t, v.History[0].Text, "removed the link “Discussion in ChatGPT”")
	for i := range 96 {
		link(fmt.Sprintf("https://example.com/%d", i), "x")
	}
	fails(t, second(f.s.CreateLink(f.ctx, c.ID, nil, "https://example.com/new", "x")), core.KindInvalid)

	ok(t, f.s.ArchiveCard(f.ctx, c.ID))
	fails(t, f.s.DeleteLink(f.ctx, v.Links[0].ID), core.KindConflict)
	fails(t, second(f.s.LinkTitle(f.ctx, c.ID, "https://example.com/pull/1")), core.KindConflict)
	ok(t, f.s.RestoreCard(f.ctx, c.ID))
	equal(t, len(must(f.s.Card(f.ctx, c.ID))(t).Links), 100)
	ok(t, f.s.ArchiveCard(f.ctx, c.ID))
	ok(t, f.s.DeleteCard(f.ctx, c.ID))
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
	equal(t, v.Comments[0].Author, core.ActorRef{Name: "Sam", PersonID: f.owner, Color: "blue"})
	equal(t, v.History[0].Text, "deleted a comment by Claude Code")
	fails(t, second(f.s.CreateComment(f.ctx, c.ID, nil, " \n")), core.KindInvalid)
}

// What was deleted can't be read back from the events before it.
func testForgotten(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, done := b.Lists[0].ID, b.Lists[1].ID
	start := must(f.db.LastSeq(f.ctx, f.owner))(t)
	has := func(text string, want int) {
		t.Helper()
		events, _, err := f.db.Since(f.ctx, f.owner, start, 1000, 1<<30)
		ok(t, err)
		n := 0
		for i, e := range events {
			equal(t, e.Seq, start+int64(i)+1) // all still there
			if e.Changes == nil {
				t.Fatalf("no list of changes: %+v", e)
			}
			for _, c := range e.Changes {
				n += strings.Count(string(c.Value), text)
			}
			n += strings.Count(e.Excerpt, text)
		}
		equal(t, n, want)
	}

	c := f.add(t, todo, "a")
	m := must(f.s.CreateComment(f.ctx, c.ID, nil, "secret one"))(t)
	must(f.s.UpdateComment(f.ctx, m.ID, "secret two"))(t)
	must(f.s.CreateComment(f.ctx, c.ID, nil, "stays"))(t)
	has("secret", 4)
	ok(t, f.s.DeleteComment(f.ctx, m.ID))
	has("secret", 0)
	has("stays", 2)

	l := must(f.s.CreateLink(f.ctx, c.ID, nil, "https://example.com/hidden", "x"))(t)
	has("hidden", 1)
	ok(t, f.s.DeleteLink(f.ctx, l.ID))
	has("hidden", 0)

	k, items, err := f.s.CreateFullChecklist(f.ctx, c.ID, "Steps", []string{"itemone", "itemtwo", "itemthree"})
	ok(t, err)
	k2 := must(f.s.CreateChecklist(f.ctx, c.ID, nil, "Others"))(t)
	must(f.s.CreateItem(f.ctx, k2.ID, nil, "kept"))(t)
	ok(t, f.s.DeleteItem(f.ctx, items[0].ID))
	count := func(text string) (n int) {
		events, _, err := f.db.Since(f.ctx, f.owner, start, 1000, 1<<30)
		ok(t, err)
		for _, e := range events {
			for _, c := range e.Changes {
				if c.Kind == "item" {
					n += strings.Count(string(c.Value), text)
				}
			}
		}
		return n
	}
	equal(t, count("itemone"), 0)
	equal(t, count("itemtwo"), 1)
	ok(t, f.s.DeleteChecklist(f.ctx, k.ID))
	equal(t, count("itemtwo"), 0)
	equal(t, count("kept"), 1)

	// A card takes everything on it along, and a list its cards, archived ones too.
	other := f.add(t, done, "other card")
	text := "secret plans"
	for _, id := range []core.ID{c.ID, other.ID} {
		must(f.s.UpdateCard(f.ctx, id, boards.CardPatch{Description: &text}))(t)
	}
	has("secret plans", 4)
	ok(t, f.s.ArchiveCard(f.ctx, c.ID))
	ok(t, f.s.DeleteCard(f.ctx, c.ID))
	has("stays", 0)
	has("secret plans", 2)
	ok(t, f.s.ArchiveCard(f.ctx, other.ID))
	ok(t, f.s.ArchiveList(f.ctx, done))
	ok(t, f.s.DeleteList(f.ctx, done))
	has("secret plans", 0)
	has("other card", 0)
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

// The same ID in capitals has to do the same with every database.
func testCapitals(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, doing := b.Lists[0], b.Lists[1]
	up := func(id core.ID) core.ID { return core.ID(strings.ToUpper(string(id))) }
	ref := func(id core.ID) *core.ID { id = up(id); return &id }

	c := must(f.s.CreateCard(f.ctx, up(todo.ID), boards.NewCard{Title: "a", Board: up(b.Board.ID)}))(t)
	k := must(f.s.CreateChecklist(f.ctx, up(c.ID), nil, "Steps"))(t)
	for _, s := range []string{"one", "two", "three"} {
		equal(t, must(f.s.CreateItem(f.ctx, up(k.ID), nil, s))(t).ChecklistID, k.ID)
	}
	items := must(f.s.Card(f.ctx, up(c.ID)))(t).Items
	if len(items) != 3 || items[0].Position >= items[1].Position || items[1].Position >= items[2].Position {
		t.Fatalf("items: %+v", items)
	}
	gone := func(id core.ID) {
		t.Helper()
		seq := must(f.db.LastSeq(f.ctx, f.owner))(t)
		events, _, err := f.db.Since(f.ctx, f.owner, seq-1, 1, 1<<20)
		ok(t, err)
		equal(t, events[0].Changes[0].ID, id)
	}
	ok(t, f.s.DeleteItem(f.ctx, up(items[0].ID)))
	gone(items[0].ID)
	m := must(f.s.CreateComment(f.ctx, c.ID, nil, "x"))(t)
	ok(t, f.s.DeleteComment(f.ctx, up(m.ID)))
	gone(m.ID)
	ok(t, f.s.DeleteChecklist(f.ctx, up(k.ID)))
	gone(k.ID)

	// Also where something goes.
	f.add(t, todo.ID, "b")
	must(f.s.CreateCard(f.ctx, todo.ID, boards.NewCard{Title: "c", Placement: boards.Placement{After: ref(c.ID)}}))(t)
	equal(t, f.titles(t, b.Board.ID, todo.ID), "a c b")
	must(f.s.MoveCard(f.ctx, up(c.ID), up(doing.ID), boards.Placement{}))(t)
	equal(t, f.titles(t, b.Board.ID, doing.ID), "a")
	must(f.s.MoveList(f.ctx, up(todo.ID), boards.Placement{After: ref(doing.ID)}))(t)
	must(f.s.MoveList(f.ctx, up(todo.ID), boards.Placement{After: ref(todo.ID)}))(t)
	equal(t, f.lists(t, b.Board.ID), "Doing, To do, Done")
	must(f.s.UpdateCard(f.ctx, up(c.ID), boards.CardPatch{Description: new("one")}))(t)
	must(f.s.UpdateCard(f.ctx, up(c.ID), boards.CardPatch{Description: new("two")}))(t)
	h := must(f.s.Card(f.ctx, c.ID))(t).History
	equal(t, must(f.s.PreviousDescription(f.ctx, up(h[0].ID)))(t).Text, "one")
	equal(t, len(must(f.s.History(f.ctx, up(c.ID), up(h[1].ID)))(t)), len(h)-2)
	ok(t, f.s.ArchiveList(f.ctx, up(todo.ID)))
	ok(t, f.s.DeleteList(f.ctx, up(todo.ID)))
	equal(t, f.lists(t, b.Board.ID), "Doing, Done")
}

func testOwners(t *testing.T, f *fixture) {
	b := f.board(t)
	c := f.add(t, b.Lists[0].ID, "a")
	k := must(f.s.CreateChecklist(f.ctx, c.ID, nil, "k"))(t)
	i := must(f.s.CreateItem(f.ctx, k.ID, nil, "i"))(t)
	m := must(f.s.CreateComment(f.ctx, c.ID, nil, "m"))(t)
	l := must(f.s.CreateLink(f.ctx, c.ID, nil, "https://example.com", "l"))(t)
	// Somebody on the same install, whom the board isn't shared with.
	stranger := f.person(t, f.owner, core.NewID(), "x")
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
		"new link":   second(f.s.CreateLink(stranger, c.ID, nil, "https://example.com", "x")),
		"title":      second(f.s.LinkTitle(stranger, c.ID, "https://example.com")),
		"link":       f.s.DeleteLink(stranger, l.ID),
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
	events, complete, err := f.db.Since(f.ctx, f.owner, b.Seq, 10, 1<<20)
	ok(t, err)
	equal(t, complete, true)
	equal(t, len(events), 1)
	e := events[0]
	// Large ones come a few at a time, and at least one.
	must(f.s.CreateCard(ctx, b.Lists[0].ID, boards.NewCard{Title: "b", Description: strings.Repeat("é", 1000)}))(t)
	must(f.s.CreateCard(ctx, b.Lists[0].ID, boards.NewCard{Title: "c"}))(t)
	for size, want := range map[int]int{1: 1, 1500: 2, 1 << 20: 3} {
		some, _, err := f.db.Since(f.ctx, f.owner, b.Seq, 10, size)
		ok(t, err)
		equal(t, len(some), want)
	}
	if e.Type != "card.created" || e.Seq != b.Seq+1 || e.CardID != c.ID || e.BoardID != b.Board.ID || !e.Actor.Automated || len(e.Changes) != 2 || e.Changes[0].Kind != "card" {
		t.Fatalf("event: %+v", e)
	}
	ok(t, f.db.Prune(f.ctx, time.Now().Add(time.Hour)))
	_, complete, err = f.db.Since(f.ctx, f.owner, 0, 10, 1<<20)
	ok(t, err)
	equal(t, complete, false)
	_, complete, err = f.db.Since(f.ctx, f.owner, must(f.db.LastSeq(f.ctx, f.owner))(t), 10, 1<<20)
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

	v := must(f.s.Activity(f.ctx, b.Board.ID, start, 0))(t)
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
	equal(t, len(must(f.s.Activity(f.ctx, b.Board.ID, v.Seq, 0))(t).Events), 0)
	part := must(f.s.Activity(f.ctx, b.Board.ID, v.Events[0].Seq, v.Events[3].Seq))(t).Events
	equal(t, len(part), 2)
	equal(t, part[0].Seq, v.Events[1].Seq)
	if _, err := f.s.Activity(f.ctx, core.NewID(), 0, 0); core.KindOf(err) != core.KindNotFound {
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
	last, _, err := f.db.Since(f.ctx, f.owner, before, 10, 1<<20)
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
	// The texts of a deleted comment are gone here too.
	es = unseen("d", "d", "d", "d", "d", "d", "d")
	for i, want := range []string{"", "", "", "", "Water it", "Twice a day", ""} {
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
	reader := must(hub.Follow(f.ctx, f.owner, f.owner, "", 0))(t)
	reader.See(map[core.ID]bool{b.Board.ID: true})
	events, complete, err := reader.Next(f.ctx)
	ok(t, err)
	equal(t, complete, true)
	equal(t, events[len(events)-1].Seq, b.Seq)

	ctx, cancel := context.WithTimeout(f.ctx, 10*time.Second)
	defer cancel()
	got := make(chan core.Event, 1)
	go func() {
		events, _, err := reader.Next(ctx)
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
	events, complete, err := f.db.Since(f.ctx, f.owner, b.Seq, 1000, 1<<20)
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
		"last cards":  second(f.s.UpdateList(f.ctx, list, boards.ListPatch{ShowLast: &minus})),
		"kind":        second(f.s.Archived(f.ctx, "file", time.Time{}, 0)),
	} {
		if core.KindOf(err) != core.KindInvalid {
			t.Errorf("%s: got %v, want invalid", what, err)
		}
	}
	must(f.s.CreateCard(f.ctx, list, boards.NewCard{Title: strings.Repeat("é", 500)}))(t)
}

func testPart(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, doing := b.Lists[0].ID, b.Lists[1].ID
	one := must(f.s.CreateCard(f.ctx, "to DO", boards.NewCard{Board: b.Board.ID, Title: "one", Description: "First"}))(t)
	two, three, old := f.add(t, todo, "two"), f.add(t, doing, "three"), f.add(t, todo, "old")
	for _, c := range []boards.Card{two, three, old, two} {
		must(f.s.CreateComment(f.ctx, c.ID, nil, "On "+c.Title))(t)
	}
	ok(t, f.s.ArchiveCard(f.ctx, old.ID))

	v := must(f.s.BoardPart(f.ctx, b.Board.ID, boards.Part{Lists: []string{" to  do ", string(todo)}, Descriptions: true, Comments: true}))(t)
	equal(t, len(v.Lists), 1)
	equal(t, len(v.Cards), 2)
	equal(t, len(v.Descriptions), 1)
	equal(t, v.Descriptions[0], boards.Description{CardID: one.ID, Text: "First"})
	equal(t, len(v.Comments), 2)
	equal(t, v.Comments[0].Text+" "+string(v.Comments[0].CardID), "On two "+string(two.ID))
	all := must(f.s.BoardPart(f.ctx, b.Board.ID, boards.Part{Comments: true}))(t)
	equal(t, fmt.Sprint(len(all.Lists), len(all.Cards), len(all.Descriptions), len(all.Comments)), "3 3 0 3")
	equal(t, must(f.s.Card(f.ctx, three.ID))(t).ListName, "Doing")

	_, err := f.s.BoardPart(f.ctx, b.Board.ID, boards.Part{Lists: []string{"Later"}})
	fails(t, err, core.KindNotFound)
	if !strings.Contains(err.Error(), "“To do”, “Doing”, “Done”") {
		t.Fatal(err)
	}
	must(f.s.CreateList(f.ctx, b.Board.ID, boards.NewList{Name: "doing"}))(t)
	_, err = f.s.MoveCard(f.ctx, one.ID, "Doing", boards.Placement{})
	fails(t, err, core.KindConflict)
	equal(t, must(f.s.MoveCard(f.ctx, one.ID, "done", boards.Placement{}))(t).ListID, b.Lists[2].ID)
	other := must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Other"}))(t)
	fails(t, second(f.s.BoardPart(f.ctx, other.ID, boards.Part{Lists: []string{string(todo)}})), core.KindNotFound)
	fails(t, second(f.s.CreateCard(f.ctx, todo, boards.NewCard{Board: other.ID, Title: "x"})), core.KindInvalid)
	fails(t, second(f.s.CreateCard(f.ctx, "To do", boards.NewCard{Title: "x"})), core.KindInvalid)
}

func testFind(t *testing.T, f *fixture) {
	b := f.board(t)
	todo := b.Lists[0].ID
	find := func(board core.ID, text string) string {
		t.Helper()
		var out []string
		for _, c := range must(f.s.FindCards(f.ctx, board, text))(t).Cards {
			out = append(out, c.Title)
		}
		return strings.Join(out, ", ")
	}
	a := must(f.s.CreateCard(f.ctx, todo, boards.NewCard{Title: "Élan login", Description: "100% on_Safari"}))(t)
	c := f.add(t, todo, "Other")
	must(f.s.CreateComment(f.ctx, c.ID, nil, "Same as the LOGIN one"))(t)
	k := must(f.s.CreateChecklist(f.ctx, c.ID, nil, "Steps"))(t)
	must(f.s.CreateItem(f.ctx, k.ID, nil, "Ask Zoé"))(t)

	equal(t, find("", "login"), "Élan login, Other") // the title counts more than being newer
	equal(t, find("", "élan SAFARI"), "Élan login")
	equal(t, find("", "zoé login"), "Other")
	equal(t, find("", "% _"), "Élan login")
	equal(t, find("", "nothing"), "")
	equal(t, find(core.ID(b.Board.Code), "login"), "Élan login, Other")
	got := must(f.s.FindCards(f.ctx, "", "élan"))(t).Cards[0]
	equal(t, got.ListName+" "+got.BoardName+" "+got.Code, "To do Work "+a.Code)
	equal(t, got.InListSince.Equal(a.InListSince), true)
	other := must(f.s.CreateBoard(f.ctx, boards.NewBoard{Name: "Else"}))(t)
	equal(t, find(other.ID, "login"), "")
	stranger := f.person(t, f.owner, core.NewID(), "x")
	equal(t, len(must(f.s.FindCards(stranger, "", "login"))(t).Cards), 0)
	fails(t, second(f.s.FindCards(f.ctx, "", " ")), core.KindInvalid)
	fails(t, second(f.s.FindCards(f.ctx, "", "a b c d e f g h i j k")), core.KindInvalid)

	ok(t, f.s.ArchiveCard(f.ctx, c.ID))
	equal(t, find("", "login"), "Élan login")
	for i := range 25 {
		f.add(t, todo, fmt.Sprint("login ", i))
	}
	many := must(f.s.FindCards(f.ctx, "", "login"))(t)
	equal(t, fmt.Sprint(len(many.Cards), many.More), "25 true")
	ok(t, f.s.ArchiveList(f.ctx, todo))
	equal(t, find("", "login"), "")
}

func testAssigned(t *testing.T, f *fixture) {
	b := f.board(t)
	bot, _ := core.ActorFrom(f.agent)
	ok(t, f.db.InsertAgent(f.ctx, f.owner, access.Agent{ID: bot.AgentID, Name: bot.Name, Color: bot.Color, CreatedAt: core.Now()}, []byte("key")))
	todo, done := b.Lists[0].ID, b.Lists[2]
	equal(t, fmt.Sprint(b.Lists[0].Done, done.Done), "false true")
	give := func(list core.ID, title, to string) boards.Card {
		return must(f.s.CreateCard(f.ctx, list, boards.NewCard{Title: title, Assignee: to}))(t)
	}
	// The titles, each with its last comment.
	has := func(ctx context.Context, person bool, list core.ID) string {
		t.Helper()
		var out []string
		for _, c := range must(f.s.Assigned(ctx, person, list))(t).Cards {
			if m := c.LastComment; m != nil {
				c.Title += " (" + m.Author.Name + ": " + m.Text + ")"
			}
			out = append(out, c.Title)
		}
		return strings.Join(out, ", ")
	}
	a := give(todo, "a", "me")
	equal(t, a.AssignedAt.Equal(a.CreatedAt), true)
	c := f.add(t, todo, "c")
	equal(t, c.AssignedAt == nil, true)
	give(todo, "b", "Sam")
	give(done.ID, "old", "me")
	f.add(t, todo, "nobody’s")
	theirs := must(f.s.CreateCard(f.agent, todo, boards.NewCard{Title: "agent’s", Assignee: "me"}))(t)

	equal(t, has(f.ctx, false, ""), "b, a")
	equal(t, has(f.agent, false, ""), "agent’s")
	equal(t, has(f.agent, true, ""), "b, a")
	c = must(f.s.Assign(f.ctx, c.ID, "me"))(t)
	equal(t, must(f.s.Card(f.ctx, c.ID))(t).Card.AssignedAt.Equal(*c.AssignedAt), true)
	equal(t, has(f.ctx, false, ""), "c, b, a")
	// A comment brings a card up. Only somebody else's shows.
	must(f.s.CreateComment(f.agent, a.ID, nil, "Which **color**?"))(t)
	equal(t, has(f.ctx, false, ""), "a (Claude Code: Which color?), c, b")
	must(f.s.CreateComment(f.ctx, a.ID, nil, "Blue"))(t)
	equal(t, has(f.ctx, false, ""), "a, c, b")
	must(f.s.CreateComment(f.agent, a.ID, nil, strings.Repeat("é ", 3000)))(t)
	if m := must(f.s.Assigned(f.ctx, false, ""))(t).Cards[0].LastComment; len([]rune(m.Text)) > 241 || !strings.HasSuffix(m.Text, "…") {
		t.Fatal(m.Text)
	}

	all := must(f.s.Assigned(f.ctx, false, ""))(t)
	equal(t, all.Cards[1].ListName+" "+all.Cards[1].ListColor+" "+all.Cards[1].BoardName+" "+all.Cards[1].Code, "To do none Work "+c.Code)
	equal(t, fmt.Sprint(all.Done), fmt.Sprint([]boards.DoneCards{{BoardID: b.Board.ID, BoardName: "Work", ListID: done.ID, ListName: "Done", ListColor: "none", Count: 1}}))
	equal(t, all.Seq, must(f.db.LastSeq(f.ctx, f.owner))(t))
	equal(t, has(f.ctx, false, done.ID), "old")
	no := false
	must(f.s.UpdateList(f.ctx, done.ID, boards.ListPatch{Done: &no}))(t)
	if got := must(f.s.Assigned(f.ctx, false, ""))(t); len(got.Cards) != 4 || len(got.Done) != 0 {
		t.Fatalf("%+v", got)
	}

	must(f.s.Assign(f.ctx, c.ID, ""))(t)
	equal(t, must(f.s.Card(f.ctx, c.ID))(t).Card.AssignedAt == nil, true)
	ok(t, f.s.ArchiveCard(f.ctx, a.ID))
	equal(t, has(f.ctx, false, ""), "old, b")
	ok(t, f.s.ArchiveList(f.ctx, done.ID))
	equal(t, has(f.ctx, false, ""), "b")
	// The agent goes, and its card is nobody's.
	ok(t, f.s.TakeBack(f.ctx, *theirs.Assignee.AgentID))
	equal(t, must(f.s.Card(f.ctx, theirs.ID))(t).Card.AssignedAt == nil, true)

	// Somebody else sees nothing of this, nor the list.
	stranger := f.person(t, f.owner, core.NewID(), "x")
	equal(t, has(stranger, false, ""), "")
	fails(t, second(f.s.Assigned(stranger, false, todo)), core.KindNotFound)
	ok(t, f.s.ArchiveBoard(f.ctx, b.Board.ID))
	equal(t, has(f.ctx, false, ""), "")
}

func testBatch(t *testing.T, f *fixture) {
	b := f.board(t)
	todo, done := b.Lists[0].ID, b.Lists[2].ID
	one := must(f.s.CreateCard(f.ctx, todo, boards.NewCard{Title: "one", Description: "Fix it. Then test it."}))(t)
	two, three := f.add(t, todo, "two"), f.add(t, todo, "three")
	seq := must(f.db.LastSeq(f.ctx, f.owner))(t)
	text := func(s string) *string { return &s }

	out := must(f.s.UpdateCards(f.agent, []boards.CardChange{
		{Card: core.ID(one.Code), List: "Done", Comment: text("Released"), CardPatch: boards.CardPatch{Replace: []boards.Replacement{{Old: "Fix it", New: "Fixed"}, {Old: " Then test it.", New: ""}}}},
		{Card: two.ID, List: done, To: boards.Placement{First: true}},
		{Card: three.ID, CardPatch: boards.CardPatch{Title: text("3")}},
		{Card: one.ID, Comment: text("Again")},
	}))(t)
	equal(t, len(out), 3)
	equal(t, fmt.Sprintf("%s %d %d, %s %s", out[0].ListName, len(out[0].Comments), out[0].Card.Comments, out[2].ListName, out[2].Card.Title), "Done 2 2, To do 3")
	equal(t, f.titles(t, b.Board.ID, done), "two one")
	v := must(f.s.Card(f.ctx, one.ID))(t)
	equal(t, v.Description, "Fixed.")
	if !v.History[len(v.History)-2].HasPrevious {
		t.Fatalf("the earlier description is gone: %+v", v.History)
	}
	// What follows the board sees one change after the other.
	events, _, err := f.db.Since(f.ctx, f.owner, seq, 100, 1<<20)
	ok(t, err)
	var types []string
	for _, e := range events {
		types = append(types, e.Type+" "+e.Code)
		if len(e.Did) == 0 || e.CardID == "" || e.ListID == "" {
			t.Fatalf("%+v", e)
		}
	}
	o, w, h := one.Code, two.Code, three.Code
	equal(t, strings.Join(types, ", "), "card.updated "+o+", card.moved "+o+", comment.created "+o+", card.moved "+w+", card.updated "+h+", comment.created "+o)

	// All or nothing.
	seq = must(f.db.LastSeq(f.ctx, f.owner))(t)
	for _, bad := range []boards.CardChange{
		{Card: three.ID, CardPatch: boards.CardPatch{Replace: []boards.Replacement{{Old: "gone", New: "x"}}}},
		{Card: three.ID, List: "Nowhere"},
		{Card: "WORK-99", Comment: text("x")},
		{Card: three.ID, Comment: text(" ")},
		{Card: three.ID},
	} {
		_, err := f.s.UpdateCards(f.ctx, []boards.CardChange{{Card: two.ID, List: todo, Comment: text("No")}, bad})
		if err == nil || !strings.HasPrefix(err.Error(), string(bad.Card)+": ") || !strings.HasSuffix(err.Error(), " No card was changed.") {
			t.Fatalf("%v", err)
		}
	}
	equal(t, must(f.db.LastSeq(f.ctx, f.owner))(t), seq)
	equal(t, f.titles(t, b.Board.ID, done), "two one")
	fails(t, second(f.s.UpdateCards(f.ctx, nil)), core.KindInvalid)
	fails(t, second(f.s.UpdateCards(f.ctx, make([]boards.CardChange, 101))), core.KindInvalid)

	// A piece of a description that isn't there exactly once.
	must(f.s.UpdateCard(f.ctx, one.ID, boards.CardPatch{Description: text("a a b")}))(t)
	replace := func(old string) error {
		return second(f.s.UpdateCard(f.ctx, one.ID, boards.CardPatch{Replace: []boards.Replacement{{Old: old, New: "c"}}}))
	}
	fails(t, replace("a"), core.KindConflict)
	fails(t, replace("d"), core.KindConflict)
	fails(t, replace(""), core.KindInvalid)
	ok(t, replace("b"))
	equal(t, must(f.s.Card(f.ctx, one.ID))(t).Description, "a a c")
	fails(t, second(f.s.UpdateCard(f.ctx, one.ID, boards.CardPatch{Description: text("x"), Replace: []boards.Replacement{{Old: "c", New: "d"}}})), core.KindInvalid)
}
