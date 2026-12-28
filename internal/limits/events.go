package limits

import (
	"context"

	"github.com/ubermuda/boardie/internal/core"
)

// Store is what this package needs from a database.
type Store interface {
	// TextSize returns the bytes of everything that a team wrote, with row more for each
	// thing. Events aren't part of it.
	TextSize(ctx context.Context, owner core.ID, row int64) (int64, error)
	// TrimEvents removes the oldest events of a team until half of most is left, when they
	// take more than that. The last one always stays. It returns what they take then.
	TrimEvents(ctx context.Context, owner core.ID, most, row int64) (left int64, err error)
}

// Size is how much an event adds to the database at most, without the event itself. It has
// everything that changed, also the lines of the history.
func Size(e core.Event) (n int64) {
	for _, c := range e.Changes {
		n += Row + int64(len(c.Value))
	}
	return n
}

// Journal keeps the events of each team under a limit.
func Journal(j core.Journal, s Store, most int64) core.Journal {
	if most == 0 {
		return j
	}
	return &journal{j, NewKept(most, func(ctx context.Context, owner core.ID, most int64) (int64, error) {
		return s.TrimEvents(ctx, owner, most, Row)
	})}
}

type journal struct {
	core.Journal
	events *Kept
}

func (j *journal) Append(ctx context.Context, owner core.ID, e core.Event) (core.Event, error) {
	e, err := j.Journal.Append(ctx, owner, e)
	if err != nil {
		return e, err
	}
	// The names, titles, and excerpt around the changes are short.
	return e, j.events.Added(ctx, owner, Size(e)+5*Row)
}
