// Package limits keeps one team from filling the disk that it shares with others. See ADR-020.
package limits

import (
	"context"
	"fmt"
	"sync"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Row is what anything in the database counts for besides its text, so that a great many
// small things can't take up room without an end.
const Row = 200

// Limit is the most that a team can store. It adds up what is saved, and only looks at how
// much there really is when that seems too much, so it costs nothing otherwise. A nil Limit
// allows everything.
type Limit struct {
	most int64
	full error
	size func(ctx context.Context, owner core.ID) (int64, error)

	mu  sync.Mutex
	all map[core.ID]*used
}

type used struct {
	mu      sync.Mutex
	size    int64 // never less than what this server saved
	pending int64 // still being saved
	known   bool
	again   time.Time // when it may be measured again
}

// New returns nil when most is 0. full is the answer when there is no room.
func New(most int64, full error, size func(ctx context.Context, owner core.ID) (int64, error)) *Limit {
	if most == 0 {
		return nil
	}
	return &Limit{most: most, full: full, size: size, all: map[core.ID]*used{}}
}

func of[T any](mu *sync.Mutex, all map[core.ID]*T, owner core.ID) *T {
	mu.Lock()
	defer mu.Unlock()
	if all[owner] == nil {
		all[owner] = new(T)
	}
	return all[owner]
}

// Take keeps n bytes free for something that is about to be saved. The caller says when that
// is over, and whether it is there now.
func (l *Limit) Take(ctx context.Context, owner core.ID, n int64) (done func(saved bool), err error) {
	if l == nil {
		return func(bool) {}, nil
	}
	u := of(&l.mu, l.all, owner)
	u.mu.Lock()
	defer u.mu.Unlock()
	if !u.known || u.size+u.pending+n > l.most {
		start := time.Now()
		if u.known && start.Before(u.again) {
			return nil, l.full
		}
		size, err := l.size(ctx, owner)
		if err != nil {
			return nil, err
		}
		// A team without room left can ask again and again. That takes 5% of the time at most.
		u.size, u.known, u.again = size, true, time.Now().Add(20*time.Since(start))
		if u.size+u.pending+n > l.most {
			return nil, l.full
		}
	}
	u.pending += n
	return func(saved bool) {
		u.mu.Lock()
		defer u.mu.Unlock()
		u.pending -= n
		if saved {
			u.size += n
		}
	}, nil
}

// Add is Take for a change to the database, inside its transaction. Should that fail after
// all, it counts until the next time everything is measured.
func (l *Limit) Add(ctx context.Context, owner core.ID, n int64) error {
	done, err := l.Take(ctx, owner, n)
	if err == nil {
		done(true)
	}
	return err
}

// Kept is for what is only kept for a while: files in the trash, and events. A team is never
// refused anything over it. When it becomes too much, the oldest goes earlier. A nil Kept
// lets everything stay.
type Kept struct {
	most int64
	trim func(ctx context.Context, owner core.ID, most int64) (left int64, err error)

	mu  sync.Mutex
	all map[core.ID]*kept
}

type kept struct {
	mu    sync.Mutex
	size  int64
	known bool
}

// NewKept returns nil when most is 0. When there is more than most, trim removes the oldest
// until half of that is left. It returns what there is then.
func NewKept(most int64, trim func(ctx context.Context, owner core.ID, most int64) (left int64, err error)) *Kept {
	if most == 0 {
		return nil
	}
	return &Kept{most: most, trim: trim, all: map[core.ID]*kept{}}
}

// Added is for after something was added.
func (k *Kept) Added(ctx context.Context, owner core.ID, n int64) error {
	if k == nil {
		return nil
	}
	u := of(&k.mu, k.all, owner)
	u.mu.Lock()
	defer u.mu.Unlock()
	if u.known && u.size+n <= k.most {
		u.size += n
		return nil
	}
	left, err := k.trim(ctx, owner, k.most)
	if err == nil {
		u.size, u.known = left, true
	}
	return err
}

// MB says how much a limit is, such as 1 GB.
func MB(n int64) string {
	if n >= 1<<10 && n%(1<<10) == 0 {
		return fmt.Sprintf("%d GB", n>>10)
	}
	return fmt.Sprintf("%d MB", n)
}
