package api

import (
	"context"
	"io"
	"net/http"
	"sync"
	"time"

	"golang.org/x/sync/semaphore"

	"github.com/ubermuda/boardie/internal/core"
)

// An upload may take as long as it needs, but it has to go on: something arrives every
// uploadPause, and after a minute at least slowest bytes a second on average. Otherwise one
// that stopped halfway would keep its connection, and its place on the disk, without an end.
var uploadPause = 30 * time.Second

const slowest = 1 << 10

type moving struct {
	io.ReadCloser
	c     *http.ResponseController
	since time.Time
	got   int64
}

func keepMoving(w http.ResponseWriter, r *http.Request) {
	r.Body = &moving{ReadCloser: r.Body, c: http.NewResponseController(w), since: time.Now()}
}

func (m *moving) Read(b []byte) (int, error) {
	until := time.Now().Add(uploadPause)
	if last := m.since.Add(time.Minute + time.Duration(m.got/slowest)*time.Second); last.Before(until) {
		until = last
	}
	m.c.SetReadDeadline(until)
	n, err := m.ReadCloser.Read(b) // removes the limit at the end, see timed
	m.got += int64(n)
	return n, err
}

// lanes let each person send a few files at a time, together with their agents and scripts.
type lanes struct {
	most int64
	wait time.Duration

	mu  sync.Mutex
	all map[core.ID]*lane
}

type lane struct {
	*semaphore.Weighted
	users int
}

// enter waits for a moment when there are too many already.
func (l *lanes) enter(ctx context.Context, person core.ID) (leave func(), err error) {
	l.mu.Lock()
	mine := l.all[person]
	if mine == nil {
		mine = &lane{Weighted: semaphore.NewWeighted(l.most)}
		if l.all == nil {
			l.all = map[core.ID]*lane{}
		}
		l.all[person] = mine
	}
	mine.users++
	l.mu.Unlock()
	gone := func() {
		l.mu.Lock()
		defer l.mu.Unlock()
		if mine.users--; mine.users == 0 {
			delete(l.all, person)
		}
	}
	ctx, cancel := context.WithTimeout(ctx, l.wait)
	defer cancel()
	if mine.Acquire(ctx, 1) != nil {
		gone()
		return nil, core.Busy("You’re sending %d files already. Try again when one of them is done.", l.most)
	}
	return func() { mine.Release(1); gone() }, nil
}
