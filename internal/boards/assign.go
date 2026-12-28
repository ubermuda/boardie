package boards

import (
	"context"
	"maps"
	"slices"
	"strings"

	"github.com/ubermuda/boardie/internal/core"
)

// A card has one assignee or none: somebody on its board, or an agent or script.

// Assign gives a card to somebody: a person on its board, or an agent or script of the
// actor's person, by ID or name. "me" is the actor, and an empty text is nobody.
func (s *Service) Assign(ctx context.Context, id core.ID, to string) (c Card, err error) {
	err = s.write(ctx, "card.assigned", func(ctx context.Context, w *write) error {
		if c, err = w.activeCard(ctx, id); err != nil {
			return err
		}
		was := c.Assignee
		if c.Assignee, err = w.somebody(ctx, c.BoardID, to); err != nil {
			return err
		}
		if same(was, c.Assignee) {
			return nil
		}
		if c.AssignedAt = nil; c.Assignee != nil {
			c.AssignedAt = ptr(core.Now())
		}
		w.assignee = c.Assignee
		if err := s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		w.setCard(c)
		return w.history(ctx, c.ID, w.assigned(was, c.Assignee), nil)
	})
	return c, err
}

func same(a, b *core.ActorRef) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.Is(*b)
}

// somebody finds who can have a card on a board, and never guesses.
func (w *write) somebody(ctx context.Context, board core.ID, ref string) (*core.ActorRef, error) {
	ref = strings.Join(strings.Fields(ref), " ")
	if ref == "" {
		return nil, nil
	}
	if strings.EqualFold(ref, "me") {
		me := w.actor.Ref()
		return &me, nil
	}
	people, err := w.s.store.BoardPeople(ctx, board)
	if err != nil {
		return nil, err
	}
	all, err := w.s.store.AgentRefs(ctx, w.person)
	if err != nil {
		return nil, err
	}
	for i, p := range people {
		all = slices.Insert(all, i, p.PersonRef.Ref())
	}
	id, _ := core.ParseID(ref)
	var found []core.ActorRef
	var names, ids []string
	for _, a := range all {
		names = append(names, a.Name)
		if a.Key() == id {
			return &a, nil
		}
		if strings.EqualFold(a.Name, ref) {
			found, ids = append(found, a), append(ids, string(a.Key()))
		}
	}
	switch len(found) {
	case 1:
		return &found[0], nil
	case 0:
		return nil, core.NotFound("There is nobody called “%s” to assign this to. It can be: %s.", short(ref), strings.Join(names, ", "))
	}
	return nil, core.Conflict("More than one is called “%s”. Use the ID of the one you mean: %s.", short(ref), strings.Join(ids, ", "))
}

// assigned says what happened, in words that read after the actor's name.
func (w *write) assigned(was, now *core.ActorRef) string {
	me := w.actor.Ref()
	switch {
	case now == nil && was.Is(me):
		return "left this card"
	case now == nil:
		return "removed " + was.To(w.person) + " from this card"
	case now.Is(me):
		return "took this card"
	}
	return "assigned this card to " + now.To(w.person)
}

// takeBack leaves the cards of somebody who goes with nobody. as is a person who still
// sees the board.
func (w *write) takeBack(ctx context.Context, as core.ID, a core.ActorRef) error {
	ids, err := w.s.store.AssignedCards(ctx, w.board, a)
	if err != nil {
		return err
	}
	for _, id := range ids {
		c, err := w.s.store.Card(ctx, as, id)
		if err != nil {
			return err
		}
		h := HistoryEntry{ID: core.NewID(), CardID: c.ID, Actor: w.actor.Ref(), Text: w.assigned(c.Assignee, nil), At: core.Now()}
		c.Assignee, c.AssignedAt = nil, nil
		if err := w.s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		if err := w.s.store.InsertHistory(ctx, h, nil); err != nil {
			return err
		}
		w.set("card", c.ID, c)
		w.set("history", h.ID, h)
	}
	return nil
}

// TakeBack leaves the cards of an agent or script that is being disconnected with nobody.
func (s *Service) TakeBack(ctx context.Context, agent core.ID) error {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return err
	}
	return s.tx.InTx(ctx, func(ctx context.Context) error {
		if err := s.journal.Lock(ctx, a.OwnerID); err != nil {
			return err
		}
		agents, err := s.store.AgentRefs(ctx, a.PersonID)
		if err != nil {
			return err
		}
		i := slices.IndexFunc(agents, func(r core.ActorRef) bool { return r.Key() == agent })
		if i < 0 {
			return nil
		}
		all, err := s.store.BoardsOf(ctx, a.PersonID)
		if err != nil {
			return err
		}
		for _, board := range slices.Sorted(maps.Keys(all)) {
			w := s.newWrite(a, core.Read)
			w.board = board
			if err := w.takeBack(ctx, a.PersonID, agents[i]); err != nil {
				return err
			}
			if len(w.changes) == 0 {
				continue
			}
			if err := core.Publish(ctx, s.journal, a, core.Event{Type: "card.assigned", BoardID: board, Did: []string{"removed " + agents[i].Name + " from its cards"}, Changes: w.changes}); err != nil {
				return err
			}
		}
		return nil
	})
}
