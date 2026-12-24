package core

import "context"

// Actor is who makes a change: the person who owns the install, or one of
// their named agents or scripts.
type Actor struct {
	OwnerID ID
	// AgentID is empty for the person.
	AgentID ID
	Name    string
}

func (a Actor) Automated() bool { return a.AgentID != "" }

func (a Actor) Ref() ActorRef { return ActorRef{Name: a.Name, Automated: a.Automated()} }

// ActorRef is how an actor appears in events, comments and card history. The
// name is the one it had at the time.
type ActorRef struct {
	Name      string `json:"name" doc:"Name of the person, agent or script"`
	Automated bool   `json:"automated" doc:"True for agents and scripts"`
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
