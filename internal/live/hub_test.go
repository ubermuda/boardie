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
		for after := int64(0); after < j.last; {
			events, ok, err := h.Next(t.Context(), owner, after)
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
