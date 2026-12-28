package boards

import (
	"cmp"
	"context"
	"slices"

	"github.com/ubermuda/boardie/internal/core"
)

// Fate is what becomes of a board when somebody on it deletes their account.
type Fate struct {
	Board Board
	// Deleted is for a board that nobody else is on. Somebody who hasn't come in yet
	// doesn't count.
	Deleted bool
	// Next becomes an admin when there would be none. It is nil when nothing changes.
	Next *Member
}

// Fates says it for each board of a person, archived ones too.
func (s *Service) Fates(ctx context.Context, person core.ID) ([]Fate, error) {
	all, err := s.store.BoardsOf(ctx, person)
	if err != nil {
		return nil, err
	}
	out := make([]Fate, 0, len(all))
	for id, alone := range all {
		b, _, err := s.store.Board(ctx, person, id)
		if err != nil {
			return nil, err
		}
		f := Fate{Board: b}
		if alone {
			people, err := s.store.BoardPeople(ctx, id)
			if err != nil {
				return nil, err
			}
			people = slices.DeleteFunc(people, func(m Member) bool { return m.ID == person || m.Invited })
			if f.Deleted = len(people) == 0; !f.Deleted {
				// Who can do the most there already. With several, it is the one who came first.
				next := slices.MaxFunc(people, func(a, b Member) int {
					return cmp.Compare(rank(a.Role), rank(b.Role))
				})
				f.Next = &next
			}
		}
		out = append(out, f)
	}
	slices.SortFunc(out, func(a, b Fate) int {
		return cmp.Or(cmp.Compare(a.Board.Name, b.Board.Name), cmp.Compare(a.Board.ID, b.Board.ID))
	})
	return out, nil
}

func rank(r core.Role) int {
	return slices.IndexFunc([]core.Role{core.Read, core.Write, core.Admin}, func(x core.Role) bool { return x == r })
}

// Depart is for somebody who deletes their account. It deletes the boards that nobody else
// is on, takes them off the others, and gives those an admin. What they did there stays,
// under the name that the actor has.
func (s *Service) Depart(ctx context.Context) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	if err := onlyPeople(ctx); err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		all, err := s.Fates(ctx, a.PersonID)
		if err != nil {
			return err
		}
		me := core.PersonRef{ID: a.PersonID, Name: a.Name, Color: a.Color, Picture: a.Picture}
		for _, f := range all {
			if f.Deleted {
				if err := s.store.DeleteBoard(ctx, f.Board.ID); err != nil {
					return err
				}
				continue
			}
			var next core.ID
			if f.Next != nil {
				next = f.Next.ID
			}
			if err := s.leave(ctx, a, f.Board.ID, me, next, "left this board"); err != nil {
				return err
			}
		}
		return nil
	})
}

// Line is an end of some lines of the history, and what comes in its place. Head is how
// those lines start.
type Line struct{ Head, Tail, Now string }

// Rename replaces the name of the actor in all that they did, and where the history names
// them. What people wrote themselves stays as it is.
func (s *Service) Rename(ctx context.Context, name string) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	return s.store.RenameEverywhere(ctx, a.OwnerID, a.PersonID, name, naming(a.Person, name))
}

// naming has every line that names somebody who didn't do it: see assigned and by. An agent
// or script is there as "Codex for Linda".
func naming(was, now string) (out []Line) {
	for _, l := range [][2]string{{"assigned this card to ", ""}, {"removed ", " from this card"}, {"edited a comment by ", ""}, {"deleted a comment by ", ""}} {
		head, end := l[0], l[1]
		out = append(out, Line{head + was + end, head + was + end, head + now + end}, Line{head, " for " + was + end, " for " + now + end})
	}
	return out
}
