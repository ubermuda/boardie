package main

import (
	"bytes"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"html"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"golang.org/x/time/rate"
)

//go:embed demo.css
var style []byte

//go:embed demo.js
var script []byte

const (
	largest   = 8 << 10 // of a request
	longest   = 2000    // characters in one text
	maxCards  = 200     // added between two resets
	maxOthers = 1000    // comments, checklists, and items
	short     = 300     // bytes of a change that isn't counted below
	mostText  = 1 << 20 // bytes of all others, between two resets
	perPlace  = 10      // open pages for each address
	source    = "https://github.com/ubermuda/boardie"
)

// allowed is everything that visitors can ask for. The rest is refused.
var allowed = func() (out []*regexp.Regexp) {
	for _, s := range []string{
		`GET /b/[A-Za-z0-9-]+`,
		`GET /assets/[^/]+`, `GET /(icon\.svg|favicon\.png|icon-192\.png|icon-512\.png|icon-maskable-512\.png|apple-touch-icon\.png|manifest\.json|licenses\.txt)`,
		`GET /api/v1/(session|boards|events)`, `GET /api/v1/boards/[^/]+(/activity)?`, `GET /api/v1/lists/[^/]+/cards`,
		`GET /api/v1/cards/[^/]+(/history)?`, `GET /api/v1/history/[^/]+/description`,
		`POST /api/v1/lists/[^/]+/cards`, `POST /api/v1/cards/[^/]+/(move|archive|restore|checklists|comments)`,
		`POST /api/v1/checklists/[^/]+/items`, `POST /api/v1/history/[^/]+/restore`,
		`PATCH /api/v1/(cards|checklists|items|comments)/[^/]+`,
		`DELETE /api/v1/(checklists|items|comments)/[^/]+`,
	} {
		out = append(out, regexp.MustCompile(`^`+s+`$`))
	}
	return out
}()

var (
	seenCall = regexp.MustCompile(`^POST /api/v1/boards/[^/]+/activity/seen$`)
	oneBoard = regexp.MustCompile(`^/api/v1/boards/[^/]+$`)
	newCard  = regexp.MustCompile(`^/api/v1/lists/[^/]+/cards$`)
	newOther = regexp.MustCompile(`/(checklists|items|comments)$`)
	// Everything that the app would make a link of.
	link = regexp.MustCompile(`(?i)//|\]\s*[(:]|www\.|href|<(https?|mailto|tel):|\S@\S+\.\S`)
)

var noDeadline time.Time

type place struct {
	reads, writes *rate.Limiter
	refusals      *rate.Limiter // that get an answer
	live          int
	site          string // whose link they followed
}

type filter struct {
	b         *boardie
	used      *traffic
	shares    *shares // of each address
	people    *visitors
	guests    *guests
	visitors  int
	home      string   // the address of the demo
	also      []string // names of other sites that lead there
	uncounted string   // the secret address that leaves out who opens it, without the slash
	proxy     *httputil.ReverseProxy
	writes    *rate.Limiter // of everybody together

	live *live
	kept *cache

	mu            sync.Mutex
	places        map[string]*place
	open          int // pages
	cards, others int
	text          int // bytes
}

func newFilter(b *boardie, used *traffic, people *visitors, visitors int) *filter {
	f := &filter{b: b, used: used, shares: &shares{most: used.max / 100}, people: people, visitors: visitors, places: map[string]*place{}, writes: rate.NewLimiter(4, 40)}
	f.live, f.kept, f.guests = newLive(b, used), newCache(), newGuests(b)
	f.live.changed = f.kept.changed
	to := &url.URL{Scheme: "http", Host: inside}
	f.proxy = &httputil.ReverseProxy{
		FlushInterval: -1,
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(to)
			if g, ok := r.In.Context().Value(guestKey{}).(*guest); ok {
				// Only what a change needs, so that nothing makes Boardie doubt that it is local.
				r.Out.Header = http.Header{"Cookie": {g.session}, "Accept-Encoding": {r.In.Header.Get("Accept-Encoding")}}
				if t := r.In.Header.Get("Content-Type"); t != "" {
					r.Out.Header.Set("Content-Type", t)
				}
				return
			}
			r.Out.Header.Del("Cookie")
			if r.In.Method == http.MethodHead {
				r.Out.Method = http.MethodGet // Boardie only knows GET
			}
			r.Out.Header.Set("Authorization", "Bearer "+b.key)
			if personal(r.In.URL.Path) {
				r.Out.Header.Set("Accept-Encoding", "identity") // changed below
			}
		},
		ModifyResponse: func(r *http.Response) error {
			r.Header.Del("Set-Cookie")
			if strings.HasPrefix(r.Request.URL.Path, "/b/") && strings.HasPrefix(r.Header.Get("Content-Type"), "text/html") {
				return f.change(r, func(text []byte) []byte { return page(b.mark(text), r.Request.Header.Get("X-Demo-Host")) })
			}
			if r.Request.URL.Path == session && r.StatusCode == http.StatusOK {
				return f.change(r, b.mark)
			}
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			if r.Context().Err() == nil {
				slog.Warn("a request failed", "error", err)
			}
			w.WriteHeader(http.StatusBadGateway) // the app tries again
		},
	}
	return f
}

type guestKey struct{} // in the context of a change, for who makes it

const session = "/api/v1/session"

// personal says whether an answer has in it who it is for.
func personal(path string) bool { return path == session || strings.HasPrefix(path, "/b/") }

func (f *filter) change(r *http.Response, how func([]byte) []byte) error {
	b, err := io.ReadAll(r.Body)
	r.Body.Close()
	if err != nil {
		return err
	}
	b = how(b)
	r.Header.Del("Content-Length")
	r.ContentLength = int64(len(b))
	r.Body = io.NopCloser(bytes.NewReader(b))
	return nil
}

// page adds the style, the script, the name of the visitor, and the address of the demo to a page.
func page(b []byte, host string) []byte {
	b = bytes.Replace(b, []byte("</head>"), []byte(`<link rel="stylesheet" href="/demo.css"><script src="/demo.js" defer></script></head>`), 1)
	b = bytes.Replace(b, []byte("</body>"), []byte(`<div class="demo"><p><span>You’re </span><b>`+slotName+`</b></p><a href="`+source+`" target="_blank" rel="noopener">Get Boardie on GitHub</a></div></body>`), 1)
	// The picture for links to the page has a whole address, which Boardie makes from its own.
	return bytes.ReplaceAll(b, []byte(`content="http://`+inside+`/`), []byte(`content="https://`+html.EscapeString(host)+`/`))
}

// forget starts the limits of what can be added again, after a reset.
func (f *filter) forget() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.cards, f.others, f.text = 0, 0, 0
	for k, p := range f.places {
		if p.live == 0 {
			delete(f.places, k)
		}
	}
}

// from is the address of a visitor. Fly.io sets the header, and replaces one
// that a visitor sends.
func from(r *http.Request) string {
	s := r.Header.Get("Fly-Client-IP")
	if s == "" {
		s, _, _ = net.SplitHostPort(r.RemoteAddr)
	}
	// Somebody with IPv6 has many addresses.
	if ip := net.ParseIP(s); ip != nil && ip.To4() == nil {
		return ip.Mask(net.CIDRMask(64, 128)).String()
	}
	return s
}

func (f *filter) place(at string) *place {
	p := f.places[at]
	if p == nil {
		if len(f.places) > 20_000 { // a flood from many addresses
			for k, p := range f.places {
				if p.live == 0 {
					delete(f.places, k)
				}
			}
		}
		p = &place{reads: rate.NewLimiter(5, 100), writes: rate.NewLimiter(1, 20), refusals: rate.NewLimiter(.2, 20)}
		f.places[at] = p
	}
	return p
}

func refuse(w http.ResponseWriter, status int, text string) {
	w.Header().Set("Content-Type", "application/problem+json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(map[string]any{"status": status, "title": http.StatusText(status), "detail": text})
}

func sorry(w http.ResponseWriter, title, text string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusServiceUnavailable)
	io.WriteString(w, `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Boardie</title><h1>`+title+`</h1><p>`+text+` <a href="`+source+`">Boardie on GitHub</a></p>`)
}

const (
	off  = "This is turned off in the demo."
	full = "The demo board is full. It starts again on the hour."
)

func (f *filter) ServeHTTP(to http.ResponseWriter, r *http.Request) {
	address, cost := from(r), priceFor(r)
	paid := func(n int) { f.used.add(n, cost); f.shares.add(address, n, cost) }
	w := &counted{ResponseWriter: to, used: f.used, empty: r.Method == http.MethodHead, paid: paid}
	to.Header().Set("X-Robots-Tag", "noindex, nofollow, noarchive")
	if r.URL.Path == "/healthz" {
		to.WriteHeader(http.StatusNoContent)
		return
	}
	if f.used.over() {
		sorry(to, "The demo is closed until next month", "It has used up its traffic for this month.")
		return
	}
	f.mu.Lock()
	p := f.place(address)
	f.mu.Unlock()
	if spent := f.shares.over(address); spent || !p.reads.Allow() {
		if !p.refusals.Allow() {
			// Answers to somebody who doesn't stop would cost more than what they ask for. Past
			// their share it isn't counted, or they could still use up the month.
			if !spent {
				paid(closing)
			}
			panic(http.ErrAbortHandler)
		}
		paid(overhead)
		w.Header().Set("Connection", "close")
		switch {
		case !spent:
			refuse(w, http.StatusTooManyRequests, "Too many requests. Wait a moment and try again.")
		case strings.HasPrefix(r.URL.Path, "/b/"):
			sorry(w, "That was a lot for one day", "The demo sent as much to your address as it can in a day. It is open again tomorrow.")
		default:
			refuse(w, http.StatusTooManyRequests, "The demo sent as much to your address as it can in a day.")
		}
		return
	}
	paid(overhead)
	if f.home != "" && slices.Contains(f.also, strings.ToLower(r.Host)) {
		// Only for now, so that these names can get a page of their own.
		w.Header().Set("Cache-Control", "no-store")
		http.Redirect(w, r, f.home, http.StatusFound)
		return
	}
	if f.uncounted != "" && r.URL.Path == "/"+f.uncounted {
		leaveOut(w, r)
		return
	}
	switch r.URL.Path {
	case "/":
		http.Redirect(w, r, "/b/DEMO", http.StatusFound)
		return
	case "/robots.txt":
		io.WriteString(w, "User-agent: *\nDisallow: /\n")
		return
	case "/demo.css":
		w.Header().Set("Content-Type", "text/css; charset=utf-8")
		w.Header().Set("Cache-Control", "public, max-age=3600")
		w.Write(style)
		return
	case "/demo.js":
		w.Header().Set("Content-Type", "text/javascript; charset=utf-8")
		w.Header().Set("Cache-Control", "public, max-age=3600")
		w.Write(script)
		return
	case "/source.tar.gz":
		http.Redirect(w, r, source, http.StatusFound)
		return
	}
	method := r.Method
	if method == http.MethodHead && !strings.HasPrefix(r.URL.Path, "/api/") {
		method = http.MethodGet // link checkers ask this way
	}
	call := method + " " + r.URL.Path
	if seenCall.MatchString(call) { // everybody shares one account, so nobody has seen anything
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if call == "GET /api/v1/agents" { // then the app doesn't offer them, or tell them who is writing
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, "[]")
		return
	}
	ok := false
	for _, a := range allowed {
		ok = ok || a.MatchString(call)
	}
	if !ok || strings.Contains(r.URL.Path, "..") {
		if method == http.MethodGet && !strings.HasPrefix(r.URL.Path, "/api/") {
			http.Redirect(w, r, "/b/DEMO", http.StatusFound)
			return
		}
		refuse(w, http.StatusForbidden, off)
		return
	}
	if method == http.MethodGet {
		// Boardie would wait for what it says it sends, and others wait for Boardie.
		r.Body, r.ContentLength, r.TransferEncoding = http.NoBody, 0, nil
		r.Header.Del("Content-Length")
		r.Header.Del("Expect")
	}
	if method != http.MethodGet {
		if !f.write(w, r, p) {
			return
		}
		f.people.wrote(r, address, time.Now())
		g := f.guest(r, address, false)
		err := f.b.wait(r.Context())
		if err == nil {
			err = f.guests.join(r.Context(), g)
		}
		if err != nil {
			slog.Warn("a visitor couldn't change anything", "error", err)
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		r = r.WithContext(context.WithValue(r.Context(), guestKey{}, g))
	}
	switch {
	case oneBoard.MatchString(r.URL.Path):
		r.URL.RawQuery = "" // it can ask for every text on the board, which is a lot of traffic
	case r.URL.Path == "/api/v1/events":
		if !f.enter(p) {
			refuse(w, http.StatusTooManyRequests, "The demo is full right now.")
			return
		}
		f.mu.Lock()
		site := p.site
		f.mu.Unlock()
		hash, counts := f.people.came(r, address, site, time.Now())
		g := f.guest(r, address, false)
		f.guests.opened(g)
		leave := func() {
			f.leave(p)
			f.guests.closed(g, time.Now())
			if counts {
				f.people.left(hash, time.Now())
			}
		}
		if err := f.live.join(to, r, paid, leave); err != nil {
			slog.Warn("a visitor couldn't follow the board", "error", err)
			leave()
			w.WriteHeader(http.StatusInternalServerError)
		}
		return
	case strings.HasPrefix(r.URL.Path, "/b/"):
		f.mu.Lock()
		none := f.open >= f.visitors
		p.site = site(r)
		f.mu.Unlock()
		if none {
			sorry(w, "The demo is full right now", "Try again in a few minutes.")
			return
		}
		r.Header.Set("X-Demo-Host", r.Host)
	}
	if method == http.MethodGet && r.Method != http.MethodHead {
		if personal(r.URL.Path) {
			isPage := r.URL.Path != session
			g := f.guest(r, address, isPage)
			if isPage {
				f.remember(w, r, g)
			}
			zip := strings.Contains(r.Header.Get("Accept-Encoding"), "gzip")
			r.Header.Set("Accept-Encoding", "")
			f.personal(w, r, g, zip)
			return
		}
		f.kept.serve(w, r, http.HandlerFunc(f.pass))
		return
	}
	f.pass(w, r)
	if method != http.MethodGet {
		f.kept.changed() // so that who made a change sees it at once
	}
}

// pass asks Boardie.
func (f *filter) pass(w http.ResponseWriter, r *http.Request) {
	if err := f.b.wait(r.Context()); err != nil {
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	f.proxy.ServeHTTP(w, r)
}

func (f *filter) enter(p *place) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.open >= f.visitors || p.live >= perPlace {
		return false
	}
	f.open++
	p.live++
	return true
}

func (f *filter) leave(p *place) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.open--
	p.live--
}

// write checks a change, and answers when it isn't allowed.
func (f *filter) write(w http.ResponseWriter, r *http.Request, p *place) bool {
	if !p.writes.Allow() || !f.writes.Allow() {
		refuse(w, http.StatusTooManyRequests, "Too many changes at once. Wait a moment and try again.")
		return false
	}
	b, err := io.ReadAll(http.MaxBytesReader(w, r.Body, largest))
	if err != nil {
		var large *http.MaxBytesError
		if errors.As(err, &large) {
			refuse(w, http.StatusRequestEntityTooLarge, "That is too long for the demo.")
		}
		return false
	}
	if len(b) > 0 {
		var v any
		if err := json.Unmarshal(b, &v); err != nil {
			refuse(w, http.StatusBadRequest, "This isn't JSON.")
			return false
		}
		if why := look(v); why != "" {
			refuse(w, http.StatusUnprocessableEntity, why)
			return false
		}
		// Written again, so that Boardie reads exactly what was checked.
		if b, err = json.Marshal(v); err != nil {
			refuse(w, http.StatusBadRequest, "This isn't JSON.")
			return false
		}
	}
	if !f.fits(len(b)) {
		refuse(w, http.StatusConflict, full)
		return false
	}
	r.Body, r.ContentLength = io.NopCloser(bytes.NewReader(b)), int64(len(b))
	r.Header.Del("Content-Length")
	if r.Method != http.MethodPost {
		return true
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	switch {
	case newCard.MatchString(r.URL.Path):
		if f.cards++; f.cards > maxCards {
			refuse(w, http.StatusConflict, full)
			return false
		}
	case newOther.MatchString(r.URL.Path):
		if f.others++; f.others > maxOthers {
			refuse(w, http.StatusConflict, full)
			return false
		}
	}
	return true
}

// fits counts long texts, because a card with many of them takes a lot of memory each time that
// somebody opens it. Short ones go on, so that nobody can stop the others from using the board.
func (f *filter) fits(n int) bool {
	if n <= short {
		return true
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.text+n > mostText {
		return false
	}
	f.text += n
	return true
}

// look says what is wrong with the texts in a change.
func look(v any) string {
	switch v := v.(type) {
	case string:
		if len([]rune(v)) > longest {
			return "That is too long for the demo."
		}
		if link.MatchString(v) {
			return "Links and email addresses are turned off in the demo."
		}
	case []any:
		for _, x := range v {
			// The server in Zig reads a list of numbers as a text. Nothing that visitors can do needs one.
			if _, is := x.(float64); is {
				return "Lists of numbers are turned off in the demo."
			}
			if why := look(x); why != "" {
				return why
			}
		}
	case map[string]any:
		for k, x := range v {
			// Pieces of a text can make a link together, or a text that is too long.
			if strings.EqualFold(k, "replace") {
				return "Changing pieces of a description is turned off in the demo."
			}
			if why := look(x); why != "" {
				return why
			}
		}
	}
	return ""
}
