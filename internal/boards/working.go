package boards

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Signs shows who is busy on a card, to everybody who has it open.
type Signs interface {
	Show(is core.Sign, d time.Duration)
	End(card, who core.ID)
}

// MostWorking is how long a sign can stay without being shown again.
const MostWorking = 30 * time.Minute

// Working shows that the actor is busy on a card, for d or, when that is zero, for as long
// as is usual. The sign goes away by itself, and once they did what it is about.
func (s *Service) Working(ctx context.Context, id core.ID, on string, d time.Duration) (c Card, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return c, err
	}
	if err := a.MayChange(); err != nil {
		return c, err
	}
	if on == "" {
		on = core.OnThinking
	}
	if on != core.OnThinking && on != core.OnComment && on != core.OnDescription {
		return c, core.Invalid("Say what you are working on: thinking, comment, or description.")
	}
	if d == 0 {
		switch {
		case a.Automated() || on == core.OnThinking:
			d = 5 * time.Minute
		case on == core.OnComment:
			d = 15 * time.Second
		default:
			d = 2 * time.Minute
		}
	}
	if d < 0 || d > MostWorking {
		return c, core.Invalid("Say for how long, up to 30 minutes.")
	}
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		c, err = s.newWrite(a, core.Write).activeCard(ctx, id)
		return err
	})
	if err == nil {
		s.signs.Show(core.Sign{CardID: c.ID, BoardID: c.BoardID, Who: a.Ref(), On: on}, d)
	}
	return c, err
}

// DoneWorking takes the sign of the actor off a card.
func (s *Service) DoneWorking(ctx context.Context, id core.ID) (c Card, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return c, err
	}
	if err := a.MayChange(); err != nil {
		return c, err
	}
	if c, err = s.card(ctx, a, id); err == nil {
		s.signs.End(c.ID, a.Ref().Key())
	}
	return c, err
}
