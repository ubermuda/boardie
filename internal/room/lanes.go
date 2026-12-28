package room

import (
	"context"
	"sync"
	"time"

	"golang.org/x/sync/semaphore"

	"github.com/ubermuda/boardie/internal/core"
)

// Lanes let each person have so much of something at a time, so that nobody takes it from the
// others. Agents and scripts have a lane of their own next to their person's, because people
// never wait for them.
type Lanes struct {
	Most int64
	Wait time.Duration // for a place, before it is refused
	Full error         // the answer then

	mu  sync.Mutex
	all map[string]*lane
}

type lane struct {
	*semaphore.Weighted
	users int
}

// Whose is the lane of an actor.
func Whose(a core.Actor) string {
	if a.Automated() {
		return "agents of " + string(a.PersonID)
	}
	return string(a.PersonID)
}

// Enter takes n places in a lane, and waits for a moment when there are too few.
func (l *Lanes) Enter(ctx context.Context, whose string, n int64) (leave func(), err error) {
	l.mu.Lock()
	mine := l.all[whose]
	if mine == nil {
		mine = &lane{Weighted: semaphore.NewWeighted(l.Most)}
		if l.all == nil {
			l.all = map[string]*lane{}
		}
		l.all[whose] = mine
	}
	mine.users++
	l.mu.Unlock()
	gone := func() {
		l.mu.Lock()
		defer l.mu.Unlock()
		if mine.users--; mine.users == 0 {
			delete(l.all, whose)
		}
	}
	if !mine.TryAcquire(n) {
		wait, cancel := context.WithTimeout(ctx, l.Wait)
		defer cancel()
		if mine.Acquire(wait, n) != nil {
			gone()
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			return nil, l.Full
		}
	}
	return sync.OnceFunc(func() { mine.Release(n); gone() }), nil
}
