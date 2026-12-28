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
	// Seats counts everybody who can sign in, in all teams. It returns a core not-found error
	// when there is no limit.
	Seats(ctx context.Context) (Seats, error)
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

// Seats is how many people fit on the server, and how many are there.
type Seats struct{ Total, Taken int }

// Left is never below 0, also when there are more people than seats, because the total was
// lowered.
func (s Seats) Left() int { return max(0, s.Total-s.Taken) }

// everyone is the owner of what is about all teams. Nobody has this ID, so no stream of
// somebody's changes has these events.
const everyone core.ID = "00000000-0000-0000-0000-000000000000"

const seatsChanged = "seats.changed"

// MovesSeats says whether an event can change how many seats there are, or are left.
func MovesSeats(e core.Event) bool {
	return e.Type == seatsChanged || e.Type == "person.changed" || e.Type == "person.removed"
}

// Seats returns a core not-found error when there is no limit.
func (s *Service) Seats(ctx context.Context) (Seats, error) {
	if s.teams {
		if v, err := s.store.Seats(ctx); core.KindOf(err) != core.KindNotFound {
			return v, err
		}
	}
	return Seats{}, core.NotFound("This Boardie has no limit on how many people can come in.")
}

// SetSeats changes the total, which fn makes from the one before. Without a limit, that is nil,
// and fn returns nil to have none. Nobody who is in has to leave.
func (s *Service) SetSeats(ctx context.Context, fn func(was *int) (*int, error)) error {
	if !s.teams {
		return core.Invalid("This Boardie is for one team. Seats are for several, with BOARDIE_TEAMS=true.")
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, everyone); err != nil {
			return err
		}
		var was *int
		v, err := s.store.Seats(ctx)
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
		return core.Publish(ctx, s.journal, core.Actor{OwnerID: everyone}, core.Event{Type: seatsChanged})
	})
}

// Room returns an error when nobody else can come in now. No seat is kept for whoever asks.
func (s *Service) Room(ctx context.Context) error {
	v, err := s.Seats(ctx)
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	if err == nil && v.Left() == 0 {
		err = core.Conflict("There are no spots left on this Boardie right now.")
	}
	return err
}

// Enter is Room for somebody who comes in with the rest of the transaction. Until that
// ends, people of other teams wait here, so two of them can't get the last seat.
func (s *Service) Enter(ctx context.Context) error {
	if !s.teams {
		return nil
	}
	if err := s.journal.Lock(ctx, everyone); err != nil {
		return err
	}
	return s.Room(ctx)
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
