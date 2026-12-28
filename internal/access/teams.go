package access

import (
	"context"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

const maxPauseMessage = 500

// Pause is why a team can't use its boards for now.
type Pause struct {
	Message string    `json:"message,omitempty" doc:"What whoever runs this server wrote to the people on the team"`
	At      time.Time `json:"at"`
}

// TeamOf returns the owner's ID of the team that somebody is on. It is for whoever runs the
// server, because it finds people in every team.
func (s *Service) TeamOf(ctx context.Context, email string) (core.ID, error) {
	p, err := s.store.PersonByEmail(ctx, strings.TrimSpace(email))
	if core.KindOf(err) == core.KindNotFound {
		return "", core.NotFound("Nobody here has the email address %s.", email)
	}
	return p.OwnerID, err
}

// PauseTeam keeps a team out until it is resumed. Its people can sign in, and see only that it
// is paused, and its agents and scripts are refused. Nothing is deleted. Pausing it again
// replaces the message.
func (s *Service) PauseTeam(ctx context.Context, owner core.ID, message string) error {
	if !s.Teams {
		return core.Invalid("Only a team can be paused, and this Boardie is for one team. BOARDIE_TEAMS=true is for several.")
	}
	message = strings.TrimSpace(message)
	if len([]rune(message)) > maxPauseMessage {
		return core.Invalid("The message can’t be longer than %d characters.", maxPauseMessage)
	}
	if err := savable(message); err != nil {
		return err
	}
	return s.store.PauseTeam(ctx, owner, Pause{Message: message, At: core.Now()})
}

// ResumeTeam does nothing when the team isn't paused.
func (s *Service) ResumeTeam(ctx context.Context, owner core.ID) error {
	return s.store.ResumeTeam(ctx, owner)
}

// Paused returns nil for a team that isn't. Without several teams it asks nobody.
func (s *Service) Paused(ctx context.Context, owner core.ID) (*Pause, error) {
	if !s.Teams {
		return nil, nil
	}
	p, err := s.store.TeamPause(ctx, owner)
	if core.KindOf(err) == core.KindNotFound {
		return nil, nil
	}
	return &p, err
}
