package boards

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"slices"
	"strings"

	"github.com/ubermuda/boardie/internal/core"
)

// Fate is what becomes of a board when somebody on it deletes their account.
type Fate struct {
	Board Board
	// Deleted is for a board that nobody else is on. Somebody who hasn't come in yet
	// doesn't count.
	Deleted bool
	// Next are those who can become its admin, because there would be none. The first one does,
	// unless the person chooses another. It is empty when nothing changes.
	Next []Member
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
			// Who can do the most there already comes first, and then who has been there longest.
			slices.SortStableFunc(people, func(a, b Member) int {
				return cmp.Compare(rank(b.Role), rank(a.Role))
			})
			f.Deleted, f.Next = len(people) == 0, people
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
// under the name that the actor has. Admins has who becomes the admin of a board, by its ID.
func (s *Service) Depart(ctx context.Context, admins map[core.ID]core.ID) error {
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
			if len(f.Next) > 0 {
				next = f.Next[0].ID
				if id, chosen := admins[f.Board.ID]; chosen {
					if !slices.ContainsFunc(f.Next, func(m Member) bool { return m.ID == id }) {
						return core.Conflict("Somebody else has to become an admin of %s, because the one you chose isn’t on it any more. Close this and open it again.", f.Board.Name)
					}
					next = id
				}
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

// RenameEvent replaces the name of a person in an event that is kept for those who were away. It
// returns the event and its number, or nil when they aren't in it.
func RenameEvent(payload []byte, person core.ID, name string, lines []Line) ([]byte, int64, error) {
	var e map[string]any
	d := json.NewDecoder(bytes.NewReader(payload))
	d.UseNumber()
	if err := d.Decode(&e); err != nil {
		return nil, 0, err
	}
	number, _ := e["seq"].(json.Number)
	seq, err := number.Int64()
	if err != nil {
		return nil, 0, err
	}
	r := renaming{person: string(person), name: name, lines: lines}
	if did, ok := e["did"].([]any); ok {
		for i := range did {
			did[i] = r.line(did[i])
		}
	}
	r.walk(e)
	if !r.changed {
		return nil, seq, nil
	}
	out, err := json.Marshal(e)
	return out, seq, err
}

type renaming struct {
	person, name string
	lines        []Line
	changed      bool
}

// walk finds people as an actor, with a personId, and as somebody on a board or a team.
func (r *renaming) walk(v any) {
	switch v := v.(type) {
	case []any:
		for _, x := range v {
			r.walk(x)
		}
	case map[string]any:
		_, named := v["name"]
		switch {
		case v["personId"] == r.person && v["automated"] == true:
			v["for"], r.changed = r.name, true
		case v["personId"] == r.person && named, v["id"] == r.person && named:
			v["name"], r.changed = r.name, true
			delete(v, "picture")
		}
		// A line of the history. Comments have a text too, which is theirs.
		if v["actor"] != nil && v["text"] != nil {
			v["text"] = r.line(v["text"])
		}
		for _, x := range v {
			r.walk(x)
		}
	}
}

func (r *renaming) line(v any) any {
	s, _ := v.(string)
	for _, l := range r.lines {
		if strings.HasPrefix(s, l.Head) && strings.HasSuffix(s, l.Tail) {
			r.changed = true
			return strings.TrimSuffix(s, l.Tail) + l.Now
		}
	}
	return v
}

// naming has every line that names somebody who didn't do it: see assigned and by. An agent
// or script is there as "Codex for Linda".
func naming(was, now string) (out []Line) {
	for _, l := range [][2]string{{"assigned this card to ", ""}, {"removed ", " from this card"}, {"edited a comment by ", ""}, {"deleted a comment by ", ""},
		{"shared this board with ", ""}, {"changed what ", " can do here"}, {"removed ", " from this board"}} {
		head, end := l[0], l[1]
		out = append(out, Line{head + was + end, head + was + end, head + now + end}, Line{head, " for " + was + end, " for " + now + end})
	}
	return out
}
