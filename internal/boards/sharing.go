package boards

import (
	"context"
	"maps"
	"slices"

	"github.com/ubermuda/boardie/internal/core"
)

// Everyone on a board can see all of it. What else they may do there goes by their role.
// Somebody's agents and scripts may do what that person may, except sharing.

// SetPerson shares a board with somebody, or changes what they may do there.
func (s *Service) SetPerson(ctx context.Context, board, person core.ID, role core.Role) (m Member, err error) {
	if !role.Valid() {
		return m, core.Invalid("Choose what they can do: read, write, or admin.")
	}
	if err := onlyPeople(ctx); err != nil {
		return m, err
	}
	err = s.manage(ctx, "board.shared", func(ctx context.Context, w *write) error {
		b, err := w.activeBoard(ctx, board)
		if err != nil {
			return err
		}
		people, err := s.store.BoardPeople(ctx, b.ID)
		if err != nil {
			return err
		}
		i := slices.IndexFunc(people, func(p Member) bool { return p.ID == person.Clean() })
		if i < 0 {
			p, err := s.store.PersonRef(ctx, w.owner, person)
			if err != nil {
				return err
			}
			if s.MostPeople > 0 && len(people) >= s.MostPeople {
				return core.Conflict("At most %d people can be on a board.", s.MostPeople)
			}
			w.tell("shared this board with " + p.Name)
		} else {
			if m = people[i]; m.Role == role {
				return nil
			}
			if role != core.Admin && lastAdmin(people, m) {
				return errLastAdmin
			}
			w.tell("changed what " + m.Name + " can do here")
		}
		if err := s.store.SetBoardPerson(ctx, b.ID, person.Clean(), role); err != nil {
			return err
		}
		if people, err = s.store.BoardPeople(ctx, b.ID); err != nil {
			return err
		}
		m = people[slices.IndexFunc(people, func(p Member) bool { return p.ID == person.Clean() })]
		w.set("member", m.ID, m)
		return nil
	})
	return m, err
}

// RemovePerson ends somebody's access to a board. Everyone can take themselves off.
func (s *Service) RemovePerson(ctx context.Context, board, person core.ID) error {
	if err := onlyPeople(ctx); err != nil {
		return err
	}
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	person = person.Clean()
	needs, did := core.Admin, ""
	if person == a.PersonID {
		needs, did = core.Read, "left this board"
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		var on core.ID
		err := s.change(ctx, needs, "board.shared", func(ctx context.Context, w *write) error {
			b, err := w.activeBoard(ctx, board)
			if err != nil {
				return err
			}
			people, err := s.store.BoardPeople(ctx, b.ID)
			if err != nil {
				return err
			}
			i := slices.IndexFunc(people, func(p Member) bool { return p.ID == person })
			if i < 0 {
				return core.NotFound("That person isn’t on this board.")
			}
			if lastAdmin(people, people[i]) {
				return errLastAdmin
			}
			on = b.ID
			w.gone("member", person)
			if err := w.takeBack(ctx, person, people[i].PersonRef.Ref()); err != nil {
				return err
			}
			w.tell(cmpOr(did, "removed "+people[i].Name+" from this board"))
			return s.store.RemoveBoardPerson(ctx, b.ID, person)
		})
		if err != nil {
			return err
		}
		return s.tellRemoved(ctx, a, on, person)
	})
}

// tellRemoved lets the one who is off a board know too: the event before this one isn't for
// them any more.
func (s *Service) tellRemoved(ctx context.Context, a core.Actor, board, person core.ID) error {
	return core.Publish(ctx, s.journal, a, core.Event{Type: "board.removed", To: []core.ID{person}, BoardID: board, Changes: []core.Change{core.Gone("board", board)}})
}

var errLastAdmin = core.Conflict("A board needs an admin. Make somebody else one first.")

// lastAdmin says whether nobody could manage the board without this person. Somebody who
// hasn't come in yet doesn't count.
func lastAdmin(people []Member, m Member) bool {
	return m.Role == core.Admin && !slices.ContainsFunc(people, func(p Member) bool {
		return p.ID != m.ID && p.Role == core.Admin && !p.Invited
	})
}

func onlyPeople(ctx context.Context) error {
	a, err := core.ActorFrom(ctx)
	if err == nil && a.Automated() {
		err = core.Forbidden("Only a person can change who is on a board.")
	}
	return err
}

// Sees returns the boards that a person can see.
func (s *Service) Sees(ctx context.Context, person core.ID) (map[core.ID]bool, error) {
	all, err := s.store.BoardsOf(ctx, person)
	for board := range all {
		all[board] = true
	}
	return all, err
}

// ManagedAlone counts the boards that nobody but this person is an admin of.
func (s *Service) ManagedAlone(ctx context.Context, person core.ID) (n int, err error) {
	all, err := s.store.BoardsOf(ctx, person)
	for _, alone := range all {
		if alone {
			n++
		}
	}
	return n, err
}

// Leave takes somebody who is being removed from the install off all boards. The owner of
// the install gets the ones that would be without an admin.
func (s *Service) Leave(ctx context.Context, person core.ID) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		p, err := s.store.PersonRef(ctx, a.OwnerID, person)
		if err != nil {
			return err
		}
		all, err := s.store.BoardsOf(ctx, person)
		if err != nil {
			return err
		}
		for _, board := range slices.Sorted(maps.Keys(all)) {
			var next core.ID
			if all[board] {
				next = a.OwnerID
			}
			if err := s.leave(ctx, a, board, p, next, "removed "+p.Name+" from this board"); err != nil {
				return err
			}
		}
		return nil
	})
}

// leave takes somebody off a board, archived or not. next is who becomes an admin of it
// instead, if anybody. The caller has locked the journal.
func (s *Service) leave(ctx context.Context, a core.Actor, board core.ID, p core.PersonRef, next core.ID, did string) error {
	w := s.newWrite(a, core.Admin)
	w.board = board
	w.gone("member", p.ID)
	if err := w.takeBack(ctx, p.ID, p.Ref()); err != nil {
		return err
	}
	e := core.Event{Type: "board.shared", BoardID: board, Did: []string{did}, Changes: w.changes}
	if err := s.store.RemoveBoardPerson(ctx, board, p.ID); err != nil {
		return err
	}
	if next != "" {
		if err := s.store.SetBoardPerson(ctx, board, next, core.Admin); err != nil {
			return err
		}
		people, err := s.store.BoardPeople(ctx, board)
		if err != nil {
			return err
		}
		i := slices.IndexFunc(people, func(m Member) bool { return m.ID == next })
		e.Changes = append(e.Changes, core.Set("member", next, people[i]))
	}
	return core.Publish(ctx, s.journal, a, e)
}
