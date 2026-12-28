package live

import (
	"context"
	"errors"
	"testing"
	"testing/synctest"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// broken can't read events for a while.
type broken struct {
	core.Journal
	last  int64
	fails int
}

func (b *broken) LastSeq(context.Context, core.ID) (int64, error) { return b.last, nil }

func (b *broken) Since(_ context.Context, _ core.ID, seq int64, limit, _ int) (all []core.Event, ok bool, err error) {
	if b.fails > 0 {
		b.fails--
		return nil, false, errors.New("the database is away")
	}
	for n := seq + 1; n <= b.last; n++ {
		all = append(all, core.Event{Seq: n})
	}
	return all, true, nil
}

func TestEventsArriveAfterADatabaseError(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		const owner = core.ID("owner")
		b := &broken{last: 4}
		h := NewHub(b, nil)
		var handled []int64
		h.On(func(_ context.Context, _ core.ID, e core.Event) { handled = append(handled, e.Seq) })
		f, err := h.Follow(t.Context(), owner, "sam", "", 4)
		if err != nil {
			t.Fatal(err)
		}
		f.See(nil)
		b.last, b.fails = 5, 3
		h.notify(t.Context(), owner, 5) // and nothing happens after it
		ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
		defer cancel()
		events, ok, err := f.Next(ctx)
		if err != nil || !ok || len(events) != 1 || events[0].Seq != 5 {
			t.Fatal(events, ok, err)
		}
		synctest.Wait()
		if len(handled) != 1 || handled[0] != 5 {
			t.Fatal(handled)
		}
	})
}
