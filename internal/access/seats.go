package access

import (
	"context"

	"github.com/ubermuda/boardie/internal/core"
)

// Seats is how many people fit on a server with several teams, and how many are there. See
// ADR-023.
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
	if s.Teams {
		if v, err := s.store.Seats(ctx); core.KindOf(err) != core.KindNotFound {
			return v, err
		}
	}
	return Seats{}, core.NotFound("This Boardie has no limit on how many people can come in.")
}

// SetSeats changes the total, which fn makes from the one before. Without a limit, that is nil,
// and fn returns nil to have none. Nobody who is in has to leave.
func (s *Service) SetSeats(ctx context.Context, fn func(was *int) (*int, error)) error {
	if !s.Teams {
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

// seatLeft returns an error when nobody else can come in now. No seat is kept for whoever asks.
func (s *Service) seatLeft(ctx context.Context) error {
	v, err := s.Seats(ctx)
	if core.KindOf(err) == core.KindNotFound {
		return nil
	}
	if err == nil && v.Left() == 0 {
		err = core.Conflict("There are no spots left on this Boardie right now.")
	}
	return err
}

// takeSeat is seatLeft for somebody who comes in with the rest of the transaction. Until that
// ends, people of other teams wait here, so two of them can't get the last seat.
func (s *Service) takeSeat(ctx context.Context) error {
	if !s.Teams {
		return nil
	}
	if err := s.journal.Lock(ctx, everyone); err != nil {
		return err
	}
	return s.seatLeft(ctx)
}

// roomInTeam returns an error when the team has as many people as it can, with those who are
// invited. The caller has locked the team.
func (s *Service) roomInTeam(ctx context.Context, owner core.ID) error {
	if s.TeamPeople == 0 {
		return nil
	}
	all, err := s.store.People(ctx, owner)
	if err == nil && len(all) >= s.TeamPeople {
		err = core.Conflict("A team can have %d people here, and yours already does.", s.TeamPeople)
	}
	return err
}

// Full says whether somebody with an invite can't come in now.
func (s *Service) Full(ctx context.Context, p Person) (bool, error) {
	if p.CanSignIn() {
		return false, nil // they have a seat already
	}
	err := s.seatLeft(ctx)
	if core.KindOf(err) == core.KindConflict {
		return true, nil
	}
	return false, err
}
