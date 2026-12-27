package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"sync"
	"time"
)

// traffic counts what was sent this month, and about what that costs. It is kept in a file, so
// that a restart doesn't start from zero.
type traffic struct {
	path string
	max  float64 // dollars
	mu   sync.Mutex
	kept struct {
		Month   string
		Bytes   int64
		Dollars float64
	}
}

// price is what Fly.io asks for a byte, by the region where a visitor comes in. It counts the
// way to the visitor, and the one from the server to that region.
type price float64

const (
	low    price = 0.026e-9 // North America and Europe
	middle price = 0.055e-9 // Asia Pacific, Oceania, and South America
	high   price = 0.17e-9  // Africa, India, and what isn't known
)

var prices = map[string]price{
	"iad": low, "ewr": low, "ord": low, "dfw": low, "lax": low, "sjc": low, "yyz": low,
	"ams": low, "arn": low, "cdg": low, "fra": low, "lhr": low,
	"nrt": middle, "sin": middle, "syd": middle, "gru": middle,
}

func priceFor(r *http.Request) price {
	if p, ok := prices[r.Header.Get("Fly-Region")]; ok {
		return p
	}
	return high
}

func openTraffic(path string, max float64) (*traffic, error) {
	t := &traffic{path: path, max: max}
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &t.kept)
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	if t.kept.Dollars == 0 { // from before it was kept
		t.kept.Dollars = float64(t.kept.Bytes) * float64(high)
	}
	return t, t.save() // fails now rather than later when it can't be written
}

func (t *traffic) month() {
	if m := time.Now().UTC().Format("2006-01"); m != t.kept.Month {
		t.kept.Month, t.kept.Bytes, t.kept.Dollars = m, 0, 0
	}
}

func (t *traffic) add(n int, p price) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.month()
	t.kept.Bytes += int64(n)
	t.kept.Dollars += float64(n) * float64(p)
}

func (t *traffic) sent() int64 {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.month()
	return t.kept.Bytes
}

func (t *traffic) over() bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.month()
	return t.kept.Dollars >= t.max
}

func (t *traffic) save() error {
	t.sent()
	t.mu.Lock()
	b, err := json.Marshal(t.kept)
	t.mu.Unlock()
	if err != nil {
		return err
	}
	if err := os.WriteFile(t.path+".new", b, 0o600); err != nil {
		return err
	}
	return os.Rename(t.path+".new", t.path)
}

// shares counts what each address costs in a day, so that one alone can't use up the month.
// It is only in memory: a restart starts again.
type shares struct {
	most  float64 // dollars for each
	mu    sync.Mutex
	day   string
	spent map[string]float64
}

// mostShares is how many addresses are counted on a day. Later ones aren't, and nobody has that many visitors.
const mostShares = 100_000

func (s *shares) add(address string, n int, p price) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if d := time.Now().UTC().Format(time.DateOnly); d != s.day {
		s.day, s.spent = d, map[string]float64{}
	}
	if _, known := s.spent[address]; known || len(s.spent) < mostShares {
		s.spent[address] += float64(n) * float64(p)
	}
}

func (s *shares) over(address string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.day == time.Now().UTC().Format(time.DateOnly) && s.spent[address] >= s.most
}

const (
	closing  = 100 // about what ending a connection without an answer costs
	overhead = 500 // about what the headers and encryption of an answer add
	patience = 15 * time.Second
)

// counted adds up an answer, and ends it when the month is used up or the
// visitor doesn't take what is sent.
type counted struct {
	http.ResponseWriter
	used  *traffic
	empty bool // only the headers were asked for
	paid  func(int)
}

func (w *counted) Unwrap() http.ResponseWriter { return w.ResponseWriter }

func (w *counted) Write(b []byte) (int, error) {
	if w.used.over() {
		return 0, errors.New("the traffic of this month is used up")
	}
	if w.empty {
		return len(b), nil
	}
	http.NewResponseController(w.ResponseWriter).SetWriteDeadline(time.Now().Add(patience))
	n, err := w.ResponseWriter.Write(b)
	w.paid(n)
	return n, err
}
