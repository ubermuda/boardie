package room

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// TestTake checks that an answer counts until it is sent, however slowly the other side
// reads.
func TestTake(t *testing.T) {
	before := patience
	patience = 50 * time.Millisecond
	t.Cleanup(func() { patience = before })
	m := New()
	took, leave := make(chan error), make(chan bool)
	ask := func(size int64) error {
		h := m.Share(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			took <- Take(r.Context(), size)
			<-leave
		}))
		go h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/", nil))
		return <-took
	}
	want := func(size int64, want error) {
		t.Helper()
		if err := ask(size); err != want {
			t.Fatalf("got %v, want %v", err, want)
		}
	}
	half := int64(all / each / 2)
	want(half, nil)
	want(half, nil)
	want(half, errBusy)
	want(free, nil) // little ones never wait
	for range 4 {
		leave <- true
	}
	want(100*all, nil) // larger than everything, so alone
	want(half, errBusy)
	leave <- true
	leave <- true
	everything(t, m)
}

// Whoever uses the app never waits for agents.
func TestPeopleDontWait(t *testing.T) {
	m := New()
	if !m.left.TryAcquire(all) {
		t.Fatal("it isn't empty")
	}
	m.Share(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		if err := Take(core.WithActor(r.Context(), core.Actor{OwnerID: "0198c0de-1111-7000-8000-000000000001", PersonID: "0198c0de-1111-7000-8000-000000000001"}), 1<<20); err != nil {
			t.Error(err)
		}
	})).ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/", nil))
}

func everything(t *testing.T, m *Room) {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	if m.left.Acquire(ctx, all) != nil {
		t.Fatal("something is still held")
	}
}

// Work can go on for a moment after its request ended.
func TestTakeAfterTheEnd(t *testing.T) {
	m := New()
	var late context.Context
	m.Share(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) { late = context.WithoutCancel(r.Context()) })).
		ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/", nil))
	if err := Take(late, 1<<20); !errors.Is(err, context.Canceled) {
		t.Fatalf("got %v", err)
	}
	everything(t, m)
}
