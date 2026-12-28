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

// Team is what whoever runs the server sees of one. It has nothing of what is on its boards.
type Team struct {
	Owner  core.ID
	People []Person // in the order they came, also those who only have an invite
	Agents int
	// LastActiveAt is when a person or an agent of theirs was last there.
	LastActiveAt *time.Time
	Pause        *Pause
}

// First is the owner, or whoever came first when the owner is gone.
func (t Team) First() Person {
	for _, p := range t.People {
		if p.Owner() {
			return p
		}
	}
	return t.People[0]
}

// AllTeams are those where somebody came in, the oldest first. It is only for whoever runs the
// server.
func (s *Service) AllTeams(ctx context.Context) ([]Team, error) {
	people, err := s.store.Everybody(ctx)
	if err != nil {
		return nil, err
	}
	agents, err := s.store.EveryAgent(ctx)
	if err != nil {
		return nil, err
	}
	paused, err := s.store.PausedTeams(ctx)
	if err != nil {
		return nil, err
	}
	var order []core.ID
	all, in := map[core.ID]*Team{}, map[core.ID]bool{}
	for _, p := range people {
		t := all[p.OwnerID]
		if t == nil {
			t = &Team{Owner: p.OwnerID}
			if pause, ok := paused[p.OwnerID]; ok {
				t.Pause = &pause
			}
			all[p.OwnerID], order = t, append(order, p.OwnerID)
		}
		t.People = append(t.People, p)
		in[p.OwnerID] = in[p.OwnerID] || p.CanSignIn()
		t.seen(p.LastActiveAt)
		for _, g := range agents[p.ID] {
			t.Agents++
			t.seen(g.LastActiveAt)
		}
	}
	var out []Team
	for _, id := range order {
		if in[id] {
			out = append(out, *all[id])
		}
	}
	return out, nil
}

func (t *Team) seen(at *time.Time) {
	if at != nil && (t.LastActiveAt == nil || at.After(*t.LastActiveAt)) {
		t.LastActiveAt = at
	}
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
