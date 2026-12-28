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

func TestLanes(t *testing.T) {
	l := &Lanes{Most: 2, Wait: 50 * time.Millisecond, Full: core.Busy("wait")}
	enter := func(who string) (func(), error) { return l.Enter(t.Context(), who, 1) }
	one, err := enter("sam")
	if err != nil {
		t.Fatal(err)
	}
	two, _ := enter("sam")
	if _, err := enter("sam"); core.KindOf(err) != core.KindBusy {
		t.Fatal(err)
	}
	other, err := enter("linda")
	if err != nil {
		t.Fatal("others wait too")
	}
	l.Wait = 5 * time.Second
	left := make(chan struct{})
	time.AfterFunc(50*time.Millisecond, func() { one(); close(left) })
	three, err := enter("sam")
	if err != nil {
		t.Fatal("it doesn't wait for the one that ends")
	}
	<-left
	two()
	three()
	other()
	if len(l.all) != 0 {
		t.Fatal(l.all)
	}
}

// What one person reads slowly keeps nobody else waiting, and neither do their agents.
func TestPeopleWaitForThemselves(t *testing.T) {
	before := patience
	patience = 50 * time.Millisecond
	t.Cleanup(func() { patience = before })
	m := New()
	ask := func(a core.Actor, then func()) (err error) {
		m.Share(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			if err = Take(core.WithActor(r.Context(), a), all); err == nil && then != nil {
				then()
			}
		})).ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/", nil))
		return err
	}
	sam, linda := core.Actor{OwnerID: "sam", PersonID: "sam"}, core.Actor{PersonID: "linda"}
	if err := ask(sam, func() {
		if err := ask(sam, nil); err != errBusy {
			t.Errorf("got %v", err)
		}
		if err := ask(linda, nil); err != nil {
			t.Errorf("linda waits for sam: %v", err)
		}
		if err := ask(core.Actor{OwnerID: "sam", PersonID: "sam", AgentID: "bot"}, nil); err != nil {
			t.Errorf("an agent waits for its person: %v", err)
		}
	}); err != nil {
		t.Fatal(err)
	}
	if len(m.own.all) != 0 {
		t.Fatal("something is still held")
	}
}
