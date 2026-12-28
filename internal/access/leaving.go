package access

import (
	"context"
	"log/slog"
	"slices"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// Somebody is what stays of a name when a person wants it gone.
const Somebody = "Someone who left"

// Leaving is what deleting an account does.
type Leaving struct {
	// Boards that stay as they are for the others aren't changed, so they are only counted.
	Deleted []boards.Board
	Passed  []boards.Fate // each has a Next
	Stay    int
	// Invited are those the person invited who haven't come in yet. Their links stop working.
	Invited []Person
	// Team says that nobody else came in, so the whole team goes with them.
	Team bool
}

var errYours = core.Conflict("This Boardie is yours, and can’t go on without you. To delete everything, remove it from your server.")

// Leaving says what DeleteMe would do for the actor. It is a conflict for the owner of an
// install that isn't for several teams.
func (s *Service) Leaving(ctx context.Context) (v Leaving, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return v, err
	}
	if a.Automated() {
		return v, core.Forbidden("Only a person can do this.")
	}
	return v, s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		v, err = s.leaving(ctx, a)
		return err
	})
}

func (s *Service) leaving(ctx context.Context, a core.Actor) (v Leaving, err error) {
	if a.PersonID == a.OwnerID && !s.Teams {
		return v, errYours
	}
	all, err := s.store.People(ctx, a.OwnerID)
	if err != nil {
		return v, err
	}
	v.Team = s.Teams && !slices.ContainsFunc(all, func(p Person) bool { return p.ID != a.PersonID && !p.Invited() })
	for _, p := range all {
		if p.Invited() && (p.By(a.PersonID) || v.Team) {
			v.Invited = append(v.Invited, p)
		}
	}
	fates, err := s.boards.Fates(ctx, a.PersonID)
	for _, f := range fates {
		switch {
		case f.Deleted:
			v.Deleted = append(v.Deleted, f.Board)
		case len(f.Next) > 0:
			v.Passed = append(v.Passed, f)
		default:
			v.Stay++
		}
	}
	return v, err
}

// DeleteMe deletes the account of the actor, who enters their password again when they have
// one. What they wrote on the boards of others stays there. With forget, so does their name.
// Admins has who becomes the admin of a board, where they don't want it to be the first of its Next.
// When nobody else on their team ever came in, the team goes with everything it has.
func (s *Service) DeleteMe(ctx context.Context, password string, forget bool, admins map[core.ID]core.ID) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	if a.Automated() {
		return core.Forbidden("Only a person can do this.")
	}
	was, err := s.store.Person(ctx, a.PersonID)
	if err != nil {
		return err
	}
	if was.PasswordHash != "" {
		if ok, err := checkPassword(ctx, password, was.PasswordHash); err != nil {
			return err
		} else if !ok {
			return core.Invalid("The password isn’t right.")
		}
	}
	var team bool
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, a.OwnerID); err != nil {
			return err
		}
		p, err := s.store.Person(ctx, a.PersonID)
		if err != nil {
			return err
		}
		if ended(ctx, p) || p.PasswordHash != was.PasswordHash {
			return core.Unauthorized("Sign in first.")
		}
		if err := s.mustKnow(ctx, p); err != nil {
			return err
		}
		v, err := s.leaving(ctx, a)
		if err != nil {
			return err
		}
		if team = v.Team; team {
			return s.deleteTeam(ctx, a.OwnerID)
		}
		for _, i := range v.Invited {
			if err := s.remove(ctx, a, i); err != nil {
				return err
			}
		}
		me := a
		if forget {
			me.Name, me.Person, me.Picture = Somebody, Somebody, ""
		}
		as := core.WithActor(ctx, me)
		if err := s.boards.Depart(as, admins); err != nil {
			return err
		}
		if err := s.store.RemovePerson(ctx, p.ID, core.Now()); err != nil {
			return err
		}
		if forget {
			if err := s.boards.Rename(ctx, Somebody); err != nil {
				return err
			}
			if err := s.store.RenameRemoved(ctx, p.ID, Somebody); err != nil {
				return err
			}
		}
		return s.tell(ctx, me, "person.removed", core.Gone("person", p.ID))
	})
	if err == nil && team {
		go s.deleteFiles(context.WithoutCancel(ctx), a.OwnerID) // there can be thousands
	}
	return err
}

// Team returns the people of a team by its ID, which is that of its owner, or by the email
// address of anybody on it. The owner can have left.
func (s *Service) Team(ctx context.Context, which string) (id core.ID, all []Person, err error) {
	if !s.Teams {
		return "", nil, core.Invalid("This Boardie is for one team. BOARDIE_TEAMS=true is for several.")
	}
	if id, err = core.ParseID(which); err != nil {
		p, err := s.store.PersonByEmail(ctx, which)
		if core.KindOf(err) == core.KindNotFound {
			return "", nil, core.NotFound("Nobody here has the email address %s.", which)
		}
		if err != nil {
			return "", nil, err
		}
		id = p.OwnerID
	}
	if all, err = s.store.People(ctx, id); err == nil && len(all) == 0 {
		err = core.NotFound("There is no team with this ID.")
	}
	return id, all, err
}

// DeleteTeam deletes a team with its people, boards, and files, at once. It also works when
// its owner never came in. It is for whoever runs an install with several teams.
func (s *Service) DeleteTeam(ctx context.Context, owner core.ID) error {
	id, _, err := s.Team(ctx, string(owner))
	if err != nil {
		return err
	}
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if _, err := s.lock(ctx, id); err != nil {
			return err
		}
		return s.deleteTeam(ctx, id)
	})
	if err == nil {
		s.deleteFiles(ctx, id)
	}
	return err
}

func (s *Service) deleteTeam(ctx context.Context, owner core.ID) error {
	if err := s.store.DeleteTeam(ctx, owner); err != nil {
		return err
	}
	return s.Door.Left(ctx)
}

// deleteFiles comes after the team is gone for sure. What is left after an error belongs to
// nobody, so the server puts it in the trash later, and deletes it from there.
func (s *Service) deleteFiles(ctx context.Context, owner core.ID) {
	if err := s.Files.DeleteTeam(ctx, owner); err != nil {
		slog.Error("deleting the files of a team failed, so they go in the trash first", "team", owner, "error", err)
	}
}
