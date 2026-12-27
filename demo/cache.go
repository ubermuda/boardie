package main

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// cache keeps answers of Boardie until something changes. Everybody sees the same board, so
// everybody can get the same answer.
type cache struct {
	mu    sync.Mutex
	round int // of what may have changed
	held  int // bytes of all answers in memory, also of those that are only being sent
	kept  map[string]*answer
	files map[string]*answer // these never change

	making chan struct{} // as many as can be asked for at once
}

var errFull = errors.New("no room for this answer")

type answer struct {
	c      *cache
	once   sync.Once
	users  int  // who wait for it, or are being sent it
	gone   bool // not kept for others any more
	size   int  // of what it holds
	full   bool // there was no room for all of it
	round  int
	since  time.Time
	status int
	header http.Header
	body   bytes.Buffer

	splitting sync.Once // see personal
	parts     []part
}

const (
	mostHeld = 24 << 20    // bytes
	forLarge = 12 << 20    // of those, so that there is always room for small answers
	small    = 256 << 10   // bytes
	longKept = time.Minute // a page also changes when Boardie finds its files on the CDN
	atOnce   = 4           // answers that Boardie makes for us
)

func newCache() *cache {
	return &cache{kept: map[string]*answer{}, files: map[string]*answer{}, making: make(chan struct{}, atOnce)}
}

// changed forgets everything but the files.
func (c *cache) changed() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.round++
	c.forget()
}

// forget drops what is kept. Answers that are still being sent take memory until they are.
func (c *cache) forget() {
	for _, a := range c.kept {
		c.drop(a)
	}
	clear(c.kept)
}

// drop is for an answer that nobody else will get.
func (c *cache) drop(a *answer) {
	a.gone = true
	if a.users == 0 {
		c.held -= a.size
		a.size = 0
	}
}

// done is called by everybody who got an answer.
func (c *cache) done(a *answer) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if a.users--; a.gone {
		c.drop(a)
	}
}

// room says whether an answer can take this many bytes more, and counts them.
func (c *cache) room(a *answer, n int) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	most := mostHeld
	if a.size+n > small {
		most = forLarge
	}
	if c.held+n > most {
		c.forget()
	}
	if c.held+n > most {
		return false
	}
	c.held += n
	a.size += n
	return true
}

// The parts of a query that mean something. With any other one, the same answer would be made
// and kept again.
var asks = map[string][]string{"activity": {"after", "before", "unseen"}, "history": {"before"}, "cards": {"from"}}

func onlyKnown(u *url.URL) string {
	q, out := u.Query(), url.Values{}
	names := asks[u.Path[strings.LastIndexByte(u.Path, '/')+1:]]
	if strings.HasPrefix(u.Path, "/b/") {
		names = []string{"files"} // for browsers that can't get them from the other address
	}
	for _, name := range names {
		if q.Has(name) {
			out.Set(name, q.Get(name))
		}
	}
	return out.Encode()
}

func (a *answer) Header() http.Header    { return a.header }
func (a *answer) WriteHeader(status int) { a.status = status }

// Write stops the answer when there is no room for it.
func (a *answer) Write(b []byte) (int, error) {
	if more := a.body.Len() + len(b) - a.body.Cap(); more > 0 {
		// What the buffer would do too, but known before.
		more = max(more, a.body.Cap(), 4<<10)
		if !a.c.room(a, more) {
			a.full = true
			return 0, errFull
		}
		a.body.Grow(a.body.Cap() + more - a.body.Len())
	}
	return a.body.Write(b)
}

// fill asks next. When that stops halfway, there is no answer.
func (a *answer) fill(next http.Handler, r *http.Request) {
	if !a.c.room(a, len(r.URL.RequestURI())+1000) {
		a.fail(http.StatusServiceUnavailable)
		return
	}
	a.c.making <- struct{}{}
	defer func() {
		<-a.c.making
		if failed := recover() != nil; a.full {
			a.fail(http.StatusServiceUnavailable)
		} else if failed {
			a.fail(http.StatusBadGateway)
		}
	}()
	next.ServeHTTP(a, r)
}

func (a *answer) fail(status int) {
	a.status, a.header, a.body = status, http.Header{}, bytes.Buffer{}
	a.c.mu.Lock()
	defer a.c.mu.Unlock()
	a.c.held -= a.size
	a.size = 0
}

// serve answers with what is kept, or asks next.
func (c *cache) serve(w http.ResponseWriter, r *http.Request, next http.Handler) {
	has := r.Header.Get("If-None-Match")
	a := c.get(r, next)
	defer c.done(a)
	for k, v := range a.header {
		w.Header()[k] = v
	}
	// The answer is for everybody, so what a browser already has is only looked at afterwards.
	if tag := a.header.Get("ETag"); a.status == http.StatusOK && tag != "" && strings.Contains(has, strings.TrimPrefix(tag, "W/")) {
		w.Header().Del("Content-Length")
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.WriteHeader(a.status)
	w.Write(a.body.Bytes())
}

// get returns what is kept, or asks next. Requests for the same wait for one answer. Whoever
// gets it calls done.
func (c *cache) get(r *http.Request, next http.Handler) *answer {
	// Few ways of compressing, so that few answers have to be kept.
	encoding := ""
	for _, e := range []string{"br", "gzip"} {
		if strings.Contains(r.Header.Get("Accept-Encoding"), e) {
			encoding = e
			break
		}
	}
	r.Header.Set("Accept-Encoding", encoding)
	for _, h := range []string{"If-None-Match", "If-Modified-Since", "If-Range", "Range"} {
		r.Header.Del(h)
	}
	r.URL.RawQuery = onlyKnown(r.URL)
	key := encoding + " " + r.URL.RequestURI()
	if strings.HasPrefix(r.URL.Path, "/b/") {
		key += " " + r.Host // a page has it in it
	}
	in := c.kept
	if strings.HasPrefix(r.URL.Path, "/assets/") {
		in, key = c.files, encoding+" "+r.URL.Path
	}
	c.mu.Lock()
	a := in[key]
	if a == nil || !strings.HasPrefix(r.URL.Path, "/assets/") && time.Since(a.since) > longKept {
		if a != nil {
			c.drop(a)
		}
		a = &answer{c: c, header: http.Header{}, status: http.StatusOK, round: c.round, since: time.Now()}
		in[key] = a
	}
	a.users++
	c.mu.Unlock()
	a.once.Do(func() {
		// Somebody who leaves must not spoil it for the others.
		a.fill(next, r.WithContext(context.WithoutCancel(r.Context())))
		c.mu.Lock()
		defer c.mu.Unlock()
		if a.status != http.StatusOK && in[key] == a {
			c.drop(a)
			delete(in, key)
		}
	})
	return a
}
