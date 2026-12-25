package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"sync"
	"time"
)

// traffic counts what was sent this month. It is kept in a file, so that a
// restart doesn't start from zero.
type traffic struct {
	path string
	max  int64
	mu   sync.Mutex
	kept struct {
		Month string
		Bytes int64
	}
}

func openTraffic(path string, max int64) (*traffic, error) {
	t := &traffic{path: path, max: max}
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &t.kept)
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	return t, t.save() // fails now rather than later when it can't be written
}

func (t *traffic) month() {
	if m := time.Now().UTC().Format("2006-01"); m != t.kept.Month {
		t.kept.Month, t.kept.Bytes = m, 0
	}
}

func (t *traffic) add(n int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.month()
	t.kept.Bytes += int64(n)
}

func (t *traffic) sent() int64 {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.month()
	return t.kept.Bytes
}

func (t *traffic) over() bool { return t.sent() >= t.max }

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

const (
	overhead = 500 // about what the headers and encryption of an answer add
	patience = 15 * time.Second
)

// counted adds up an answer, and ends it when the month is used up or the
// visitor doesn't take what is sent.
type counted struct {
	http.ResponseWriter
	used  *traffic
	empty bool // only the headers were asked for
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
	w.used.add(n)
	return n, err
}
