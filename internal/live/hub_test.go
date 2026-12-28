package live

import (
	"bytes"
	"context"
	"encoding/json"
	"testing"

	"github.com/ubermuda/boardie/internal/core"
)

// journal has events with a text of a given size.
type journal struct {
	core.Journal
	last int64
	size int
}

func (j *journal) LastSeq(context.Context, core.ID) (int64, error) { return j.last, nil }

func (j *journal) Since(_ context.Context, _ core.ID, seq int64, limit, size int) (all []core.Event, ok bool, err error) {
	text := append(append([]byte{'"'}, bytes.Repeat([]byte{'a'}, j.size)...), '"')
	for n := seq + 1; n <= j.last && len(all) < limit && len(all)*j.size < size; n++ {
		all = append(all, core.Event{Seq: n, Changes: []core.Change{{Kind: "description", Value: json.RawMessage(bytes.Clone(text))}}})
	}
	return all, true, nil
}

func TestLongTextsAreNotAllKeptInMemory(t *testing.T) {
	const owner = core.ID("owner")
	for _, c := range []struct{ size, least, most int }{{200_000, 30, 42}, {100, kept, kept}} {
		j := &journal{size: c.size}
		h := NewHub(j, nil)
		h.notify(t.Context(), owner, 1)
		j.last = 1200
		h.notify(t.Context(), owner, j.last)
		held := h.topics[owner].events
		if len(held) < c.least || len(held) > c.most || held[len(held)-1].Seq != j.last {
			t.Fatalf("with %d bytes each, %d events are held", c.size, len(held))
		}
		// Whoever is behind still gets every one of them.
		f, err := h.Follow(t.Context(), owner, "sam", "", 0)
		if err != nil {
			t.Fatal(err)
		}
		f.See(nil)
		for after := int64(0); after < j.last; {
			events, ok, err := f.Next(t.Context())
			if err != nil || !ok || len(events) == 0 {
				t.Fatal(ok, err)
			}
			for _, e := range events {
				if after++; e.Seq != after {
					t.Fatalf("got %d instead of %d", e.Seq, after)
				}
			}
		}
	}
}

func TestDeletedTextsLeaveMemory(t *testing.T) {
	comment := func(id core.ID) core.Event {
		return core.Event{CardID: "c", Comment: id, Excerpt: "text", Changes: []core.Change{core.Set("comment", id, "text"), core.Set("card", "c", "front")}}
	}
	before := []core.Event{comment("a"), comment("b")}
	now := forget(before, []core.Event{{CardID: "c", Changes: []core.Change{core.Gone("comment", "a"), core.Set("card", "c", "front")}}})
	if now[0].Excerpt != "" || len(now[0].Changes) != 1 || now[0].Changes[0].Kind != "card" || now[1].Excerpt == "" || len(now[1].Changes) != 2 {
		t.Fatalf("after a comment was deleted: %+v", now)
	}
	if before[0].Excerpt == "" || len(before[0].Changes) != 2 {
		t.Fatal("changed what a reader may be reading")
	}
	now = forget(before, []core.Event{{CardID: "c", Changes: []core.Change{core.Gone("card", "c")}}})
	if len(now[0].Changes)+len(now[1].Changes) != 0 || now[1].Excerpt != "" {
		t.Fatalf("after the card was deleted: %+v", now)
	}
}

// What counts something by itself has to count again after a hole.
func TestTellsThatEventsMayBeMissing(t *testing.T) {
	h, told := NewHub(&memory{}, nil), 0
	h.OnGap(func() { told++ })
	h.notify(t.Context(), "owner", 0)
	if told != 0 {
		t.Fatal("nothing was missed yet")
	}
	h.notify(t.Context(), "", 0)
	if told != 1 {
		t.Fatalf("told %d times, not once", told)
	}
}
