package mcpserver

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func impatient(t *testing.T) {
	before := patience
	patience = 50 * time.Millisecond
	t.Cleanup(func() { patience = before })
}

// TestRoomForFiles checks that a file counts until its answer is sent, however slowly the
// other side reads.
func TestRoomForFiles(t *testing.T) {
	impatient(t)
	m := newRoom()
	read, leave := make(chan error), make(chan bool)
	h := m.limit(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		read <- forFile(r.Context(), mostFile)
		<-leave
	}))
	ask := func() error {
		go h.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("POST", "/mcp", strings.NewReader("{}")))
		return <-read
	}
	for i := range allFiles / mostFile {
		if err := ask(); err != nil {
			t.Fatalf("file %d: %v", i+1, err)
		}
	}
	if err := ask(); err != errBusy {
		t.Fatalf("one too many got %v", err)
	}
	leave <- true // any of them, also the one that got nothing
	leave <- true
	if err := ask(); err != nil {
		t.Fatalf("after others were done: %v", err)
	}
	for range allFiles / mostFile {
		leave <- true
	}
	everything(t, m)
}

// everything checks that nothing is held any more.
func everything(t *testing.T, m *room) {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	if m.files.Acquire(ctx, allFiles) != nil || m.bodies.Acquire(ctx, allBodies) != nil {
		t.Fatal("something is still held")
	}
}

// A tool can go on for a moment after its request ended.
func TestRoomAfterTheAgentLeft(t *testing.T) {
	m := newRoom()
	var late context.Context
	m.limit(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { late = context.WithoutCancel(r.Context()) })).
		ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("POST", "/mcp", strings.NewReader("{}")))
	if err := forFile(late, mostFile); !errors.Is(err, context.Canceled) {
		t.Fatalf("got %v", err)
	}
	everything(t, m)
}

func TestRoomForMessages(t *testing.T) {
	impatient(t)
	m := newRoom()
	inside, leave := make(chan bool), make(chan bool)
	h := m.limit(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { inside <- true; <-leave }))
	send := func(size int64) *httptest.ResponseRecorder {
		w, r := httptest.NewRecorder(), httptest.NewRequest("POST", "/mcp", strings.NewReader("{}"))
		r.ContentLength = size
		h.ServeHTTP(w, r)
		return w
	}
	if w := send(mostBody + 1); w.Code != http.StatusRequestEntityTooLarge || !strings.Contains(w.Body.String(), "boardie file add") {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	// One that doesn't say how large it is counts as the largest.
	for range allBodies / mostBody {
		go send(-1)
		<-inside
	}
	if w := send(mostBody); w.Code != http.StatusServiceUnavailable || w.Header().Get("Retry-After") == "" {
		t.Fatalf("one too many got %d", w.Code)
	}
	go send(100) // small ones never wait
	<-inside
	for range allBodies/mostBody + 1 {
		leave <- true
	}
	everything(t, m)
}
