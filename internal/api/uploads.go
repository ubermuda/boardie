package api

import (
	"io"
	"net/http"
	"time"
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
