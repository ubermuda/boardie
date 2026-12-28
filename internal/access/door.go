package access

import (
	"context"

	"github.com/ubermuda/boardie/internal/core"
)

// Door has a say in who can be invited and come in. Without one, the owner of a team invites
// as many people as they like, and everybody with an invite gets in.
type Door interface {
	// Room returns an error when nobody else can come in now.
	Room(ctx context.Context) error
	// Enter is Room for somebody who comes in with the rest of the transaction.
	Enter(ctx context.Context) error
	// Invites says whether everybody on a team can invite people, and not only its owner.
	Invites() bool
	// InviteLeft returns an error when somebody who invited this many can't invite another.
	InviteLeft(invited int) error
	// Left is for after a whole team is gone, with the rest of the transaction.
	Left(ctx context.Context) error
}

type open struct{}

func (open) Room(context.Context) error  { return nil }
func (open) Enter(context.Context) error { return nil }
func (open) Invites() bool               { return false }
func (open) InviteLeft(int) error        { return nil }
func (open) Left(context.Context) error  { return nil }

// asInviter returns the actor, when they can invite people.
func (s *Service) asInviter(ctx context.Context, asOwner func(context.Context) (core.Actor, error)) (core.Actor, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil || !s.Door.Invites() || a.Automated() || a.PersonID == a.OwnerID {
		return asOwner(ctx)
	}
	return a, nil
}

// mayManage returns an error when somebody isn't theirs to remove, or to make a new link for.
func mayManage(a core.Actor, p Person) error {
	if a.PersonID == a.OwnerID || p.By(a.PersonID) && p.Invited() {
		return nil
	}
	return core.Forbidden("Only the owner of this Boardie can do that.")
}

// inviteLeft returns an error when the actor can't invite anybody else. Whoever was removed
// doesn't count. The caller has locked the team.
func (s *Service) inviteLeft(ctx context.Context, a core.Actor) error {
	all, err := s.store.People(ctx, a.OwnerID)
	if err != nil {
		return err
	}
	n := 0
	for _, p := range all {
		if p.By(a.PersonID) {
			n++
		}
	}
	return s.Door.InviteLeft(n)
}

// Full says whether somebody with an invite can't come in now.
func (s *Service) Full(ctx context.Context, p Person) (bool, error) {
	if p.CanSignIn() {
		return false, nil // they were in already
	}
	err := s.Door.Room(ctx)
	if core.KindOf(err) == core.KindConflict {
		return true, nil
	}
	return false, err
}
