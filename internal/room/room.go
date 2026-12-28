// Package room keeps large answers from using up the memory of the server. Whoever is
// about to read much says so first, and waits while they have too much already. See
// ADR-021.
package room

import (
	"context"
	"net/http"
	"sync"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

const (
	// all is what large answers can take together for one person, and as much for their agents.
	all = 192 << 20
	// each is what one byte takes while it is made into an answer: there are several
	// copies, some of them longer. The most we measured is 18.
	each = 18
	// free is so little text that it isn't counted.
	free = 16 << 10
)

// These are variables for tests, which can't wait that long.
var (
	patience = 15 * time.Second // for others to be done
	transfer = 2 * time.Minute  // for one large answer to go over the network
)

var errBusy = core.Busy("The server is busy with other large answers. Wait a moment and try again.")

// Room is the memory for the answers of one server.
type Room struct{ own Lanes }

func New() *Room {
	return &Room{Lanes{Most: all, Wait: patience, Full: errBusy}}
}

// share is what one request has.
type share struct {
	room *Room
	out  *http.ResponseController

	mu    sync.Mutex
	leave []func()
	over  bool
}

type shareKey struct{}

// Share lets a request use Take. What it took is free again when its answer is sent,
// because somebody who reads slowly keeps it in memory all that time.
func (m *Room) Share(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s := &share{room: m, out: http.NewResponseController(w)}
		defer s.end()
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), shareKey{}, s)))
	})
}

func (s *share) end() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.over = true
	for _, leave := range s.leave {
		leave()
	}
}

// Part gives a part of a long answer a share of its own, which ends before the answer does.
// So each part can use Take, and only takes room while it is made.
func Part(ctx context.Context) (part context.Context, end func()) {
	s, ok := ctx.Value(shareKey{}).(*share)
	if !ok {
		return ctx, func() {}
	}
	own := &share{room: s.room, out: s.out}
	return context.WithValue(ctx, shareKey{}, own), own.end
}

// Take waits until there is room to answer with this many bytes from the database or a
// file. Call it before a transaction starts, which would keep others waiting too, and once
// for each request, because two that wait for each other's second part never end. One that
// is larger than all there is gets everything, and is then the only one.
func Take(ctx context.Context, size int64) error {
	s, ok := ctx.Value(shareKey{}).(*share)
	if !ok || size <= free {
		return nil
	}
	n := min(size*each, all)
	a, _ := core.ActorFrom(ctx) // strangers can't read much, and share a lane
	leave, err := s.room.own.Enter(ctx, Whose(a), n)
	if err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.over { // whoever asked is gone already
		leave()
		return context.Canceled
	}
	s.leave = append(s.leave, leave)
	s.out.SetWriteDeadline(time.Now().Add(transfer))
	return nil
}
