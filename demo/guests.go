package main

import (
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"hash/maphash"
	mix "math/rand/v2"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"slices"
	"strings"
	"sync"
	"time"
)

// To Boardie, a visitor is one of many people that are made together with the board, so
// everybody sees who did what. Names are given and never typed. Whoever has been away the
// longest gives their name to somebody new.

var (
	moods = strings.Fields(`Bold Brave Breezy Bright Calm Cheerful Clever Cozy Curious Dapper Dreamy
		Eager Friendly Gentle Graceful Happy Honest Humble Jolly Kind Lively Lucky Mellow Merry Nimble
		Patient Playful Plucky Polite Proud Quiet Sleepy Spirited Sunny Swift Thoughtful Tidy
		Whimsical Witty Zesty`)
	birds = strings.Fields(`Avocet Blackbird Finch Flamingo Goldfinch Heron Hummingbird Kestrel
		Kingfisher Lark Magpie Nightingale Osprey Owl Pelican Penguin Plover Puffin Robin Sparrow
		Starling Swallow Toucan Woodpecker Wren`)
)

const cookie = "demo" // holds the token of a guest, until the browser is closed

type guest struct {
	name    string
	id      string
	session string // the cookie for Boardie
	me      []byte // what the app knows about them, as JSON

	joining sync.Mutex // while they are put on the board
	on      int        // the board they are on, which is a new one after each reset

	// Those of the lock of all guests.
	token   string
	browser uint64
	known   bool // the browser has shown the token, so nobody else gets it
	seen    time.Time
	open    int // pages
}

type guests struct {
	b *boardie

	mu       sync.Mutex
	all      []*guest
	board    int
	secret   maphash.Seed
	tokens   map[string]*guest
	browsers map[uint64]*guest // for those without a cookie
}

func newGuests(b *boardie) *guests {
	all := slices.Clone(b.people)
	mix.Shuffle(len(all), func(i, j int) { all[i], all[j] = all[j], all[i] })
	return &guests{b: b, all: all, board: 1, secret: maphash.MakeSeed(), tokens: map[string]*guest{}, browsers: map[uint64]*guest{}}
}

// who is the guest that a request comes from. A page gives a new one to a browser that has none.
func (g *guests) who(r *http.Request, address string, page bool, at time.Time) *guest {
	var h maphash.Hash
	h.SetSeed(g.secret)
	for _, s := range []string{address, r.UserAgent(), r.Header.Get("Accept-Language")} {
		h.WriteString(s)
		h.WriteByte(0)
	}
	k := h.Sum64()

	g.mu.Lock()
	defer g.mu.Unlock()
	if c, err := r.Cookie(cookie); err == nil {
		if p := g.tokens[c.Value]; p != nil {
			p.known, p.seen = true, at
			return p
		}
	}
	// Without a cookie, a page can come from another device just like this one.
	if p := g.browsers[k]; p != nil && !(page && p.known) {
		p.seen = at
		return p
	}
	p := slices.MinFunc(g.all, func(a, b *guest) int {
		return cmp.Or(cmp.Compare(min(a.open, 1), min(b.open, 1)), a.seen.Compare(b.seen))
	})
	if p.open == 0 { // or there are more visitors than names, and some share one
		delete(g.tokens, p.token)
		if g.browsers[p.browser] == p {
			delete(g.browsers, p.browser)
		}
		p.token, p.browser, p.known = rand.Text(), k, false
		g.tokens[p.token] = p
	}
	g.browsers[k] = p
	p.seen = at
	return p
}

func (g *guests) opened(p *guest) {
	g.mu.Lock()
	defer g.mu.Unlock()
	p.open++
}

func (g *guests) closed(p *guest, at time.Time) {
	g.mu.Lock()
	defer g.mu.Unlock()
	p.open--
	p.seen = at
}

// back is called when the board has been put back, with nobody on it.
func (g *guests) back() {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.board++
}

// join puts a guest on the board before their first change. Not everybody from the start,
// because a page holds everyone who is on it.
func (g *guests) join(ctx context.Context, p *guest) error {
	g.mu.Lock()
	board := g.board
	g.mu.Unlock()
	p.joining.Lock()
	defer p.joining.Unlock()
	if p.on == board {
		return nil
	}
	// As an admin, they can also take away what others wrote. The filter refuses the rest.
	err := g.b.call(ctx, "PUT", "/boards/"+g.b.code+"/people/"+p.id, map[string]any{"role": "admin"}, nil)
	if err == nil {
		p.on = board
	}
	return err
}

// invite makes the people that visitors can be.
func (b *boardie) invite(ctx context.Context) error {
	// What a page says about whoever looks at it, when Boardie makes it for everybody.
	var err error
	if b.everybody, err = b.me(ctx, http.Header{"Authorization": {"Bearer " + b.key}}); err != nil {
		return err
	}
	n := 0
	for _, mood := range moods {
		for _, bird := range birds {
			if n == b.most {
				return nil
			}
			p, err := b.person(ctx, mood+" "+bird, n)
			if err != nil {
				return fmt.Errorf("adding a person: %w", err)
			}
			b.people = append(b.people, p)
			n++
		}
	}
	return nil
}

func (b *boardie) person(ctx context.Context, name string, n int) (*guest, error) {
	// Boardie lets few people in from the same address at once, and each of them is local.
	from := net.Dialer{LocalAddr: &net.TCPAddr{IP: net.IPv4(127, 1, byte(n/250), byte(1+n%250))}}
	jar, err := cookiejar.New(nil)
	if err != nil {
		return nil, err
	}
	line := &http.Transport{DialContext: from.DialContext}
	defer line.CloseIdleConnections()
	if err := b.callAs(ctx, &http.Client{Jar: jar, Transport: line}, "POST", "/people", map[string]any{"name": name}, nil); err != nil {
		return nil, err
	}
	p := &guest{name: name}
	for _, c := range jar.Cookies(&url.URL{Scheme: "http", Host: inside, Path: "/api/v1/session"}) {
		p.session += "; " + c.Name + "=" + c.Value
	}
	p.session = strings.TrimPrefix(p.session, "; ")
	if p.me, err = b.me(ctx, http.Header{"Cookie": {p.session}}); err != nil {
		return nil, err
	}
	var is struct{ ID, Name string }
	if err := json.Unmarshal(p.me, &is); err != nil || is.ID == "" || is.Name != name {
		return nil, fmt.Errorf("%s came in as %q: %w", name, is.Name, err)
	}
	p.id = is.ID
	return p, nil
}

// me is what Boardie tells the app about somebody.
func (b *boardie) me(ctx context.Context, header http.Header) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", "http://"+inside+"/api/v1/session", nil)
	if err != nil {
		return nil, err
	}
	req.Header = header
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	var s struct{ Person json.RawMessage }
	if err := json.NewDecoder(res.Body).Decode(&s); err != nil {
		return nil, err
	}
	if len(s.Person) == 0 {
		return nil, fmt.Errorf("nobody is in: %d", res.StatusCode)
	}
	return bytes.Clone(s.Person), nil
}
