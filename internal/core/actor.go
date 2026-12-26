package core

import "context"

// Actor is who makes a change: a person, or one of their named agents or scripts.
type Actor struct {
	// OwnerID is the person who owns the install.
	OwnerID ID
	// PersonID is who it is, or whose agent or script. It decides which boards there are.
	PersonID ID
	// Person is the name of that person.
	Person string
	// AgentID is empty for a person.
	AgentID ID
	Name    string
	// Color is the agent's or the person's. An agent's never changes.
	Color string
	// Icon is empty when none was chosen or found yet, and for a person.
	Icon string
	// Picture is empty for an agent, and for a person without one.
	Picture string
	// ReadOnly is for an agent that can look at everything and change nothing.
	ReadOnly bool
}

// MayChange fails for an agent with read-only access. The API and MCP ask first,
// for everything that isn't marked as reading. The modules and Publish ask again.
func (a Actor) MayChange() error {
	if a.ReadOnly {
		return Forbidden("You have read-only access, so you can’t change anything. Whoever connected you can change that in Settings, under “Agents and scripts”.")
	}
	return nil
}

func (a Actor) Automated() bool { return a.AgentID != "" }

func (a Actor) Ref() ActorRef {
	r := ActorRef{Name: a.Name, Automated: a.Automated(), PersonID: a.PersonID, Color: a.Color, Icon: a.Icon, Picture: a.Picture}
	if a.Automated() {
		r.AgentID, r.For = &a.AgentID, a.Person
	}
	return r
}

// PersonActor is the actor for a person of the install that owner owns.
func PersonActor(owner ID, p PersonRef) Actor {
	return Actor{OwnerID: owner, PersonID: p.ID, Person: p.Name, Name: p.Name, Color: p.Color, Picture: p.Picture}
}

// ActorRef is how an actor appears in events, comments and card history. An agent or
// script has the name it had at the time. In comments and card history, a person has the
// one they have now.
type ActorRef struct {
	Name      string `json:"name" doc:"Name of the person, agent or script"`
	Automated bool   `json:"automated" doc:"True for agents and scripts"`
	PersonID  ID     `json:"personId,omitempty" doc:"The person, or whose agent or script it is"`
	For       string `json:"for,omitempty" doc:"With an agent or script: the name of the person it belongs to"`
	AgentID   *ID    `json:"agentId,omitempty" doc:"The agent or script, which may be disconnected by now. Not in card history"`
	Color     string `json:"color,omitempty" doc:"Its color. Not in card history for agents and scripts"`
	Icon      string `json:"icon,omitempty" doc:"Its icon, if it has one. Not in card history"`
	Picture   string `json:"picture,omitempty" doc:"With a person: changes with their picture, and left out when they have none"`
}

// Resolve fills in what is known now about the person of a stored actor. Nil is somebody
// who isn't known any more.
func (r ActorRef) Resolve(person *ID, name, color, picture *string) ActorRef {
	if person == nil {
		return r
	}
	r.PersonID = *person
	switch {
	case name == nil:
	case r.Automated:
		r.For = *name
	default:
		r.Name, r.Color, r.Picture = *name, *color, *picture
	}
	return r
}

// Key is the ID of the agent or script, or of the person.
func (r ActorRef) Key() ID {
	if r.AgentID != nil {
		return *r.AgentID
	}
	return r.PersonID
}

// Is says whether both are the same person, agent or script.
func (r ActorRef) Is(o ActorRef) bool { return r.Key() == o.Key() }

// To is the name that somebody reads: agents and scripts of other people come with the name
// of whoever they belong to.
func (r ActorRef) To(person ID) string {
	if r.For == "" || r.PersonID == person {
		return r.Name
	}
	return r.Name + " for " + r.For
}

type actorKey struct{}

func WithActor(ctx context.Context, a Actor) context.Context {
	return context.WithValue(ctx, actorKey{}, a)
}

func ActorFrom(ctx context.Context) (Actor, error) {
	a, ok := ctx.Value(actorKey{}).(Actor)
	if !ok || a.OwnerID == "" || a.PersonID == "" {
		return Actor{}, Unauthorized("Sign in, or use a valid key.")
	}
	return a, nil
}
