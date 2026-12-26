package main

import (
	"bytes"
	"context"
	"net/http"
	"strings"
	"sync"
	"time"
)

// cache keeps answers of Boardie until something changes. Everybody sees the same board, so
// everybody can get the same answer.
type cache struct {
	mu    sync.Mutex
	round int // of what may have changed
	size  int
	kept  map[string]*answer
	files map[string]*answer // these never change
}

type answer struct {
	once   sync.Once
	round  int
	since  time.Time
	status int
	header http.Header
	body   bytes.Buffer
}

const (
	mostKept = 4 << 20     // bytes
	longKept = time.Minute // a page also changes when Boardie finds its files on the CDN
)

func newCache() *cache { return &cache{kept: map[string]*answer{}, files: map[string]*answer{}} }

// changed forgets everything but the files.
func (c *cache) changed() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.round++
	c.size = 0
	clear(c.kept)
}

func (a *answer) Header() http.Header         { return a.header }
func (a *answer) WriteHeader(status int)      { a.status = status }
func (a *answer) Write(b []byte) (int, error) { return a.body.Write(b) }

// fill asks next. When that stops halfway, there is no answer.
func (a *answer) fill(next http.Handler, r *http.Request) {
	defer func() {
		if recover() != nil {
			a.status, a.header = http.StatusBadGateway, http.Header{}
			a.body.Reset()
		}
	}()
	next.ServeHTTP(a, r)
}

// serve answers with what is kept, or asks next. Requests for the same wait for one answer.
func (c *cache) serve(w http.ResponseWriter, r *http.Request, next http.Handler) {
	// Few ways of compressing, so that few answers have to be kept.
	encoding := ""
	for _, e := range []string{"br", "gzip"} {
		if strings.Contains(r.Header.Get("Accept-Encoding"), e) {
			encoding = e
			break
		}
	}
	r.Header.Set("Accept-Encoding", encoding)
	// The answer is for everybody, so what a browser already has is only looked at afterwards.
	has := r.Header.Get("If-None-Match")
	for _, h := range []string{"If-None-Match", "If-Modified-Since", "If-Range", "Range"} {
		r.Header.Del(h)
	}
	key := encoding + " " + r.Host + r.URL.RequestURI()
	in := c.kept
	if strings.HasPrefix(r.URL.Path, "/assets/") {
		in, key = c.files, encoding+" "+r.URL.Path
	}
	c.mu.Lock()
	a := in[key]
	if a == nil || !strings.HasPrefix(r.URL.Path, "/assets/") && time.Since(a.since) > longKept {
		a = &answer{header: http.Header{}, status: http.StatusOK, round: c.round, since: time.Now()}
		in[key] = a
	}
	c.mu.Unlock()
	a.once.Do(func() {
		// Somebody who leaves must not spoil it for the others.
		a.fill(next, r.WithContext(context.WithoutCancel(r.Context())))
		c.mu.Lock()
		defer c.mu.Unlock()
		if a.status != http.StatusOK {
			if in[key] == a {
				delete(in, key)
			}
			return
		}
		if a.round == c.round && in[key] == a && !strings.HasPrefix(r.URL.Path, "/assets/") {
			if c.size += a.body.Len() + len(key) + 1000; c.size > mostKept {
				c.size = 0
				clear(c.kept)
			}
		}
	})
	for k, v := range a.header {
		w.Header()[k] = v
	}
	if tag := a.header.Get("ETag"); a.status == http.StatusOK && tag != "" && strings.Contains(has, strings.TrimPrefix(tag, "W/")) {
		w.Header().Del("Content-Length")
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.WriteHeader(a.status)
	w.Write(a.body.Bytes())
}
