package live

import (
	"context"
	"maps"
	"slices"
	"testing"
	"testing/synctest"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// memory is a journal in memory, which can lose its oldest events.
type memory struct {
	core.Journal
	events []core.Event
	last   int64
}

func (m *memory) LastSeq(context.Context, core.ID) (int64, error) { return m.last, nil }

func (m *memory) Since(_ context.Context, _ core.ID, seq int64, limit, _ int) ([]core.Event, bool, error) {
	i := slices.IndexFunc(m.events, func(e core.Event) bool { return e.Seq > seq })
	if i < 0 {
		return nil, m.last <= seq, nil
	}
	all := m.events[i:min(i+limit, len(m.events))]
	return all, all[0].Seq == seq+1, nil
}

type fixture struct {
	*testing.T
	journal *memory
	hub     *Hub
	boards  map[core.ID]map[core.ID]bool // who sees what
}

func (x *fixture) happens(all ...core.Event) {
	for _, e := range all {
		x.journal.last++
		e.Seq = x.journal.last
		x.journal.events = append(x.journal.events, e)
	}
	x.hub.notify(x.Context(), "owner", x.journal.last)
}

func (x *fixture) follow(person, board core.ID) *Follower {
	x.Helper()
	f, err := x.hub.Follow(x.Context(), "owner", person, board, x.journal.last)
	if err != nil {
		x.Fatal(err)
	}
	f.See(maps.Clone(x.boards[person]))
	x.sleeps(f)
	return f
}

// wakes returns the numbers of the events that a follower wakes up with, or false when it
// sleeps on.
func (x *fixture) wakes(f *Follower) ([]int64, bool) {
	x.Helper()
	ctx, cancel := context.WithTimeout(x.Context(), time.Second)
	defer cancel()
	events, ok, err := f.Next(ctx)
	if err != nil {
		return nil, false
	}
	if !ok {
		x.Fatal("it has to start over")
	}
	var all []int64
	for _, e := range events {
		all = append(all, e.Seq)
	}
	return all, true
}

func (x *fixture) expect(f *Follower, want ...int64) {
	x.Helper()
	if got, _ := x.wakes(f); !slices.Equal(got, want) {
		x.Fatalf("woke up with %v instead of %v", got, want)
	}
}

func (x *fixture) sleeps(f *Follower) {
	x.Helper()
	if got, woke := x.wakes(f); woke {
		x.Fatalf("woke up with %v", got)
	}
}

func test(t *testing.T, fn func(x *fixture)) {
	synctest.Test(t, func(t *testing.T) {
		j := &memory{last: 10}
		fn(&fixture{t, j, NewHub(j, nil), map[core.ID]map[core.ID]bool{"sam": {"home": true, "work": true}, "linda": {"garden": true}}})
	})
}

func on(board core.ID) core.Event { return core.Event{Type: "card.updated", BoardID: board} }

func TestOnlyThoseOnTheBoardWakeUp(t *testing.T) {
	test(t, func(x *fixture) {
		sam, one, linda := x.follow("sam", ""), x.follow("sam", "home"), x.follow("linda", "")
		x.happens(on("work"))
		x.expect(sam, 11)
		x.sleeps(one)
		x.sleeps(linda)
		// What it slept through isn't read again.
		x.happens(on("garden"), on("garden"), on("home"))
		x.expect(sam, 14)
		x.expect(one, 14)
		x.expect(linda, 12, 13, 14)
		x.happens(core.Event{Type: "person.changed"})
		for _, f := range []*Follower{sam, one, linda} {
			x.expect(f, 15)
		}
		x.happens(core.Event{Type: "activity.seen", BoardID: "garden", To: []core.ID{"sam"}})
		x.expect(sam, 16)
		x.sleeps(linda)
		for _, f := range []*Follower{sam, one, linda} {
			f.Close()
		}
		for _, topic := range x.hub.topics {
			if len(topic.all)+len(topic.unsure)+len(topic.byBoard)+len(topic.byPerson) > 0 {
				t.Fatal("somebody who left is still there")
			}
		}
	})
}

func TestSomebodyPutOnABoardMissesNothing(t *testing.T) {
	test(t, func(x *fixture) {
		linda := x.follow("linda", "")
		before := maps.Clone(x.boards["linda"])
		x.happens(core.Event{Type: "board.shared", BoardID: "home", Changes: []core.Change{core.Set("member", "linda", "")}})
		x.expect(linda, 11)
		// This comes before Linda's boards were read again.
		x.happens(on("home"))
		linda.See(map[core.ID]bool{"garden": true, "home": true})
		x.expect(linda, 12)
		x.happens(on("home"))
		x.expect(linda, 13)
		x.happens(on("work"))
		x.sleeps(linda)
		// Boards that were read before somebody was put on another one.
		x.happens(core.Event{Type: "board.created", BoardID: "new", Actor: core.ActorRef{PersonID: "linda"}})
		linda.See(before)
		x.happens(on("new"))
		x.expect(linda, 15, 16)
		linda.See(map[core.ID]bool{"garden": true, "new": true})
		x.happens(on("home"))
		x.sleeps(linda)
		x.happens(on("new"))
		x.expect(linda, 18)
		// And the last thing about one.
		x.happens(core.Event{Type: "board.removed", BoardID: "new", To: []core.ID{"linda"}})
		x.expect(linda, 19)
		linda.See(before)
		x.happens(on("new"))
		x.sleeps(linda)
	})
}

func TestEverybodyStartsOverAfterAHole(t *testing.T) {
	test(t, func(x *fixture) {
		linda := x.follow("linda", "")
		x.happens(on("work"))
		x.sleeps(linda)
		x.journal.last += 5
		x.happens(on("work"))
		if _, ok, err := linda.Next(t.Context()); ok || err != nil {
			t.Fatal("it wasn't told", err)
		}
		linda.Restart(x.journal.last)
		linda.See(x.boards["linda"])
		x.sleeps(linda)
		x.happens(on("work"))
		x.sleeps(linda)
		x.happens(on("garden"))
		x.expect(linda, 19)
		// Ahead of the database.
		linda.Restart(100)
		if _, ok, err := linda.Next(t.Context()); ok || err != nil {
			t.Fatal("it wasn't told", err)
		}
	})
}

func TestSignsWakeThoseOnTheBoard(t *testing.T) {
	test(t, func(x *fixture) {
		signs := NewSigns()
		signs.Tell(x.hub.Nudge)
		sam, linda := x.follow("sam", ""), x.follow("linda", "")
		signs.Show(core.Sign{CardID: "card", BoardID: "home", On: core.OnThinking, Who: core.ActorRef{PersonID: "kim"}}, time.Minute)
		if got, woke := x.wakes(sam); !woke || got != nil {
			t.Fatal(got, woke)
		}
		x.sleeps(sam)
		x.sleeps(linda)
		if n := len(signs.On(func(b core.ID) bool { return b == "home" })); n != 1 {
			t.Fatal(n)
		}
		if n := len(signs.On(func(b core.ID) bool { return b == "garden" })); n != 0 {
			t.Fatal(n)
		}
		signs.End("card", "kim")
		if _, woke := x.wakes(sam); !woke {
			t.Fatal("it slept through the end of a sign")
		}
	})
}
