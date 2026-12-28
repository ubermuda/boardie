package limits

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

var errFull = errors.New("full")

func TestLimit(t *testing.T) {
	ctx, there, asked := t.Context(), map[core.ID]int64{"a": 50}, 0
	l := New(100, errFull, func(_ context.Context, owner core.ID) (int64, error) { asked++; return there[owner], nil })
	is := func(owner core.ID, n int64, want error, times int) {
		t.Helper()
		if err := l.Add(ctx, owner, n); err != want {
			t.Fatal(err)
		}
		if asked != times {
			t.Fatalf("measured %d times, not %d", asked, times)
		}
	}
	is("a", 30, nil, 1)
	is("a", 20, nil, 1)
	is("b", 100, nil, 2)
	// More was taken than there is, so there is room after all.
	there["a"] = 60
	l.all["a"].again = time.Time{}
	is("a", 40, nil, 3)
	there["a"] = 100
	l.all["a"].again = time.Time{}
	is("a", 1, errFull, 4)
	// Not measured again right away.
	l.all["a"].again = time.Now().Add(time.Hour)
	is("a", 1, errFull, 4)
	// What isn't saved in the end gives its room back.
	there["c"] = 90
	done, err := l.Take(ctx, "c", 10)
	if err != nil {
		t.Fatal(err)
	}
	l.all["c"].again = time.Time{}
	is("c", 1, errFull, 6)
	done(false)
	is("c", 10, nil, 6)
	if New(0, errFull, nil).Add(ctx, "a", 1<<60) != nil {
		t.Fatal("0 is no limit")
	}
}

// Many at once never get more than there is.
func TestLimitAtOnce(t *testing.T) {
	var mu sync.Mutex
	var there, most int64
	l := New(100, errFull, func(context.Context, core.ID) (int64, error) {
		mu.Lock()
		defer mu.Unlock()
		return there, nil
	})
	var all sync.WaitGroup
	for i := range 200 {
		all.Go(func() {
			done, err := l.Take(t.Context(), "a", 7)
			if err != nil {
				return
			}
			saved := i%3 > 0
			if saved {
				mu.Lock()
				there += 7
				most = max(most, there)
				mu.Unlock()
			}
			done(saved)
		})
	}
	all.Wait()
	if most > 100 || most < 70 {
		t.Fatal(most)
	}
}

func TestKept(t *testing.T) {
	ctx, there, trims := t.Context(), int64(0), 0
	k := NewKept(100, func(_ context.Context, _ core.ID, most int64) (int64, error) {
		if trims++; there > most {
			there = most / 2
		}
		return there, nil
	})
	for range 100 {
		there += 10
		if err := k.Added(ctx, "a", 10); err != nil || there > 100 {
			t.Fatal(there, err)
		}
	}
	if trims > 20 {
		t.Fatal(trims)
	}
}
