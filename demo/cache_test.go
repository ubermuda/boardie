package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestWhatABrowserHasIsItsOwn(t *testing.T) {
	c, asked := newCache(), 0
	get := func(has string) int {
		r := httptest.NewRequest("GET", "/icon.svg", nil)
		r.Header.Set("If-None-Match", has)
		w := httptest.NewRecorder()
		c.serve(w, r, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			asked++
			if r.Header.Get("If-None-Match") != "" {
				t.Error("one browser's own copy decides for the others")
			}
			w.Header().Set("ETag", `"a"`)
			w.Write([]byte("icon"))
		}))
		return w.Code
	}
	if got := []int{get(`W/"a"`), get(""), get(`"b"`)}; got[0] != 304 || got[1] != 200 || got[2] != 200 || asked != 1 {
		t.Errorf("got %v, asked %d times", got, asked)
	}
}

// stuck is a visitor who doesn't take the answer until let.
type stuck struct {
	*httptest.ResponseRecorder
	reached, let chan struct{}
}

func (s stuck) Write(b []byte) (int, error) {
	s.reached <- struct{}{}
	<-s.let
	return len(b), nil
}

func TestAnswersBeingSentTakeRoom(t *testing.T) {
	c := newCache()
	get := func(w http.ResponseWriter, path string, size int) {
		c.serve(w, httptest.NewRequest("GET", path, nil), http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			for range size / 1024 {
				if _, err := w.Write(make([]byte, 1024)); err != nil {
					panic(http.ErrAbortHandler) // as a proxy does
				}
			}
		}))
	}
	status := func(path string, size int) int { w := httptest.NewRecorder(); get(w, path, size); return w.Code }
	if got := status("/huge", 2*forLarge); got != 503 {
		t.Errorf("an answer larger than all there is: got %d", got)
	}
	s, left := stuck{httptest.NewRecorder(), make(chan struct{}), make(chan struct{})}, make(chan struct{})
	const slow = 3
	for i := range slow {
		go func() { get(s, "/slow/"+string(rune('a'+i)), 2<<20); left <- struct{}{} }()
		<-s.reached
		c.changed() // what isn't kept any more still takes memory
	}
	if got := status("/large", forLarge/2); got != 503 {
		t.Errorf("no room for a large answer: got %d", got)
	}
	if got := status("/small", 100<<10); got != 200 {
		t.Errorf("a small answer: got %d", got)
	}
	close(s.let)
	for range slow {
		<-left
	}
	if got := status("/large", forLarge/2); got != 200 {
		t.Errorf("once there is room again: got %d", got)
	}
	c.changed()
	if c.held != 0 {
		t.Errorf("%d bytes still count", c.held)
	}
}

func TestOnlyKnownQueries(t *testing.T) {
	f, got := start(t, 10, 1e9)
	asked := func(path string) string { *got = ""; ask(f, "GET", path, ""); return *got }
	if asked("/api/v1/cards/1?a=1") == "" || asked("/api/v1/cards/1?a=2") != "" {
		t.Error("the same card should be asked for once")
	}
	asked("/b/DEMO")
	if s := asked("/b/DEMO?files=own&a=1"); s != "GET /b/DEMO?files=own Bearer visitors " {
		t.Errorf("a page with the server's own files: got %q", s)
	}
	if s := asked("/api/v1/boards/DEMO/activity?a=1&before=5"); s != "GET /api/v1/boards/DEMO/activity?before=5 Bearer visitors " {
		t.Errorf("got %q", s)
	}
}
