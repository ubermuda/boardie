package core

import "context"

// Actor is who makes a change: the person who owns the install, or one of
// their named agents or scripts.
type Actor struct {
	OwnerID ID
	// AgentID is empty for the person.
	AgentID ID
	Name    string
	// Color is the agent's. It never changes.
	Color string
	// Icon is empty when none was chosen or found yet.
	Icon string
	// ReadOnly is for an agent that can look at everything and change nothing.
	ReadOnly bool
}

// MayChange fails for an agent with read-only access. The API and MCP ask first,
// for everything that isn't marked as reading. The modules and Publish ask again.
func (a Actor) MayChange() error {
	if a.ReadOnly {
		return Forbidden("You have read-only access, so you can’t change anything. The owner can change that in Settings, under “Agents and scripts”.")
	}
	return nil
}

func (a Actor) Automated() bool { return a.AgentID != "" }

func (a Actor) Ref() ActorRef {
	r := ActorRef{Name: a.Name, Automated: a.Automated(), Color: a.Color, Icon: a.Icon}
	if a.Automated() {
		r.AgentID = &a.AgentID
	}
	return r
}

// ActorRef is how an actor appears in events, comments and card history. The
// name is the one it had at the time.
type ActorRef struct {
	Name      string `json:"name" doc:"Name of the person, agent or script"`
	Automated bool   `json:"automated" doc:"True for agents and scripts"`
	AgentID   *ID    `json:"agentId,omitempty" doc:"The agent or script, which may be disconnected by now. Not in card history"`
	Color     string `json:"color,omitempty" doc:"Its color. Not in card history"`
	Icon      string `json:"icon,omitempty" doc:"Its icon, if it has one. Not in card history"`
}

type actorKey struct{}

func WithActor(ctx context.Context, a Actor) context.Context {
	return context.WithValue(ctx, actorKey{}, a)
}

func ActorFrom(ctx context.Context) (Actor, error) {
	a, ok := ctx.Value(actorKey{}).(Actor)
	if !ok || a.OwnerID == "" {
		return Actor{}, Unauthorized("Sign in, or use a valid key.")
	}
	return a, nil
}
