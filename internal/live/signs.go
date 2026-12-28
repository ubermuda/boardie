package live

import (
	"context"
	"encoding/json"
	"maps"
	"sync"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Signs says who is busy on which card right now. It is only kept in memory: a sign is
// worth nothing a few minutes later.
type Signs struct {
	mu sync.Mutex
	// By board. What is in it is replaced on every change, so that readers can keep it.
	now  map[core.ID]map[SignKey]*sign
	tell func(board core.ID) // see Tell
}

// SignKey is a card, and the person, agent, or script on it. Each has one sign for a card.
type SignKey struct{ Card, Who core.ID }

type sign struct {
	core.Sign
	since time.Time // when it was last shown
	until time.Time
	timer *time.Timer
}

func NewSigns() *Signs {
	return &Signs{now: map[core.ID]map[SignKey]*sign{}, tell: func(core.ID) {}}
}

// Tell calls fn when signs on a board are different. Call it before anything else.
func (s *Signs) Tell(fn func(board core.ID)) { s.tell = fn }

// On returns the signs on the boards that sees says yes to.
func (s *Signs) On(sees func(board core.ID) bool) map[SignKey]*sign {
	s.mu.Lock()
	defer s.mu.Unlock()
	var all map[SignKey]*sign
	for board, on := range s.now {
		if !sees(board) {
			continue
		}
		if all == nil {
			all = map[SignKey]*sign{}
		}
		maps.Copy(all, on)
	}
	return all
}

// Show puts a sign up for some time, or keeps it up for that long from now.
func (s *Signs) Show(is core.Sign, d time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	k := SignKey{is.CardID, is.Who.Key()}
	at := core.Now()
	if old := s.now[is.BoardID][k]; old != nil {
		if old.On == is.On {
			old.since, old.until = at, at.Add(d)
			old.timer.Reset(d)
			return
		}
		old.timer.Stop()
	}
	n := &sign{Sign: is, since: at, until: at.Add(d)}
	n.timer = time.AfterFunc(d, func() {
		// It may have been shown again just now.
		s.end(func(o *sign) bool { return o == n && !core.Now().Before(o.until) })
	})
	s.replace(is.BoardID, func(all map[SignKey]*sign) { all[k] = n })
}

// End takes a sign down.
func (s *Signs) End(card, who core.ID) {
	s.end(func(o *sign) bool { return o.CardID == card && o.Who.Key() == who })
}

func (s *Signs) end(which func(*sign) bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for board, on := range s.now {
		found := false
		for _, o := range on {
			found = found || which(o)
		}
		if !found {
			continue
		}
		s.replace(board, func(all map[SignKey]*sign) {
			for k, o := range all {
				if which(o) {
					o.timer.Stop()
					delete(all, k)
				}
			}
		})
	}
}

func (s *Signs) replace(board core.ID, fn func(map[SignKey]*sign)) {
	all := maps.Clone(s.now[board])
	if all == nil {
		all = map[SignKey]*sign{}
	}
	fn(all)
	if s.now[board] = all; len(all) == 0 {
		delete(s.now, board)
	}
	s.tell(board)
}

// Handle takes signs down because of what happened: what somebody was busy with is there,
// or they may not be on the card any more. It is for Hub.On.
func (s *Signs) Handle(_ context.Context, _ core.ID, e core.Event) {
	s.end(func(o *sign) bool {
		switch e.Type {
		case "card.archived", "card.deleted":
			if e.CardID == o.CardID {
				return true
			}
		case "board.archived", "board.deleted":
			return e.BoardID == o.BoardID
		}
		for _, c := range e.Changes {
			switch c.Kind {
			case "person":
				if c.Value == nil && c.ID == o.Who.PersonID {
					return true
				}
			case "member":
				if e.BoardID == o.BoardID && c.ID == o.Who.PersonID {
					return true
				}
			case "agent":
				var is struct{ ReadOnly, Paused bool }
				if c.ID == o.Who.Key() && (json.Unmarshal(c.Value, &is) != nil || is.ReadOnly || is.Paused) {
					return true
				}
			}
		}
		// Events come a moment later, so the sign may be for what comes next.
		if e.CardID != o.CardID || !e.Actor.Is(o.Who) || o.since.After(e.At) {
			return false
		}
		switch o.On {
		case core.OnComment:
			return e.Type == "comment.created"
		case core.OnDescription:
			return e.Type == "card.updated"
		}
		return true
	})
}
