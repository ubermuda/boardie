// Package beta is what only a hosted Boardie in beta needs: a number of seats for the whole
// server, a number of invites for each person, and a waiting list. The rest of Boardie works without it, and
// asks it through access.Door. See ADR-023, which also lists its other files.
package beta

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/core"
)

// Service is an access.Door.
type Service struct {
	store   Store
	tx      core.Transactor
	journal core.Journal
	// teams is false on any server that isn't for several of them, where nothing here applies.
	teams bool
	each  int

	List // the waiting list, see waiting.go
}

// Store is what this package needs from a database.
type Store interface {
	// Seats counts everybody who can sign in, or has an invite that works then, in all teams.
	// It returns a core not-found error when there is no limit.
	Seats(ctx context.Context, now time.Time) (Seats, error)
	SetSeats(ctx context.Context, total int) error
	RemoveSeats(ctx context.Context) error

	// Waiting has the oldest first. AddWaiting does nothing for an address that is there.
	Waiting(ctx context.Context) ([]Waiting, error)
	WaitingByEmail(ctx context.Context, email string) (Waiting, error)
	AddWaiting(ctx context.Context, w Waiting) error
	RemoveWaiting(ctx context.Context, id core.ID) error
	RemoveOldWaiting(ctx context.Context, before time.Time) error
	// InvitedTeams are the owners of teams that nobody came into yet, the oldest first.
	InvitedTeams(ctx context.Context) ([]access.Person, error)
}

// NewService takes how many people each person on a team can invite. With 0, only its owner
// can, and as many as they like.
func NewService(store Store, tx core.Transactor, journal core.Journal, teams bool, each int) *Service {
	return &Service{store: store, tx: tx, journal: journal, teams: teams, each: each}
}

// Seats is how many people fit on the server, how many are in, and how many more have an
// invite that still works. Both take a seat.
type Seats struct{ Total, In, Invited int }

// Left is never below 0, also when there are more people than seats, because the total was
// lowered.
func (s Seats) Left() int { return max(0, s.Total-s.In-s.Invited) }

// everyone is the owner of what is about all teams. Nobody has this ID, so no stream of
// somebody's changes has these events.
const everyone core.ID = "00000000-0000-0000-0000-000000000000"

const seatsChanged = "seats.changed"

// MovesSeats says whether an event can change how many seats there are, or are left. An invite
// that runs out has none.
func MovesSeats(e core.Event) bool {
	return e.Type == seatsChanged || e.Type == "person.removed"
}

// late is how long a seat is kept after an invite ran out, for whoever is coming in with it at
// that moment. Otherwise somebody else could get the same seat.
const late = time.Minute

func (s *Service) count(ctx context.Context) (Seats, error) {
	return s.store.Seats(ctx, core.Now().Add(-late))
}

// Seats returns a core not-found error when there is no limit.
func (s *Service) Seats(ctx context.Context) (Seats, error) {
	if s.teams {
		if v, err := s.count(ctx); core.KindOf(err) != core.KindNotFound {
			return v, err
		}
	}
	return Seats{}, core.NotFound("This Boardie has no limit on how many people can come in.")
}

// SetSeats changes the total, which fn makes from the one before. Without a limit, that is nil,
// and fn returns nil to have none. Nobody who is in has to leave,
// and invites that were sent still work.
func (s *Service) SetSeats(ctx context.Context, fn func(was *int) (*int, error)) error {
	if !s.teams {
		return core.Invalid("This Boardie is for one team. Seats are for several, with BOARDIE_TEAMS=true.")
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, everyone); err != nil {
			return err
		}
		var was *int
		v, err := s.count(ctx)
		if err == nil {
			was = &v.Total
		} else if core.KindOf(err) != core.KindNotFound {
			return err
		}
		total, err := fn(was)
		if err != nil {
			return err
		}
		if total == nil {
			err = s.store.RemoveSeats(ctx)
		} else {
			err = s.store.SetSeats(ctx, *total)
		}
		if err != nil {
			return err
		}
		return s.moved(ctx)
	})
}

// Left tells those who watch the seats that a team is gone, whose own events are gone too.
func (s *Service) Left(ctx context.Context) error {
	if !s.teams {
		return nil
	}
	return s.moved(ctx)
}

func (s *Service) moved(ctx context.Context) error {
	return core.Publish(ctx, s.journal, core.Actor{OwnerID: everyone}, core.Event{Type: seatsChanged})
}

// Take gives a seat to somebody who is invited with the rest of the transaction. Until that
// ends, whoever invites somebody in another team waits here, so two of them can't take the
// last seat.
func (s *Service) Take(ctx context.Context) error {
	if !s.teams {
		return nil
	}
	if err := s.journal.Lock(ctx, everyone); err != nil {
		return err
	}
	v, err := s.count(ctx)
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	if err != nil {
		return err
	}
	if v.Left() == 0 {
		return core.Conflict("There are no spots left on this Boardie right now.")
	}
	return s.moved(ctx)
}

// Invites says whether everybody on a team can invite people, and not only its owner.
func (s *Service) Invites() bool { return s.each > 0 }

// InviteLeft returns an error when somebody has invited as many people as they can.
func (s *Service) InviteLeft(invited int) error {
	switch {
	case s.each == 0 || invited < s.each:
		return nil
	case s.each == 1:
		return core.Conflict("You can invite one person, and you already did.")
	}
	return core.Conflict("You can invite %d people, and you already did.", s.each)
}
