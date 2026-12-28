package boards

import (
	"context"

	"github.com/ubermuda/boardie/internal/core"
)

// AssignedCard is a card that somebody has, with where it is.
type AssignedCard struct {
	Card
	ListName  string `json:"listName"`
	ListColor string `json:"listColor"`
	BoardName string `json:"boardName"`
	// LastComment has only the start of the text.
	LastComment *Comment `json:"lastComment,omitempty" doc:"The last comment, with only the start of its text and without Markdown. Left out when whoever has the card wrote it"`
}

// DoneCards says how many cards somebody has in a list for cards that are done.
type DoneCards struct {
	BoardID   core.ID `json:"boardId"`
	BoardName string  `json:"boardName"`
	ListID    core.ID `json:"listId"`
	ListName  string  `json:"listName"`
	ListColor string  `json:"listColor"`
	Count     int     `json:"count"`
}

type Assigned struct {
	Seq   int64          `json:"seq" doc:"Last event included"`
	Cards []AssignedCard `json:"cards" doc:"What was assigned or commented on last comes first"`
	Done  []DoneCards    `json:"done" doc:"How many more there are in lists that mean done"`
	More  bool           `json:"more,omitempty" doc:"True when there are others, older than these"`
}

const (
	maxAssigned = 500
	// maxSaid is enough of a comment for the three lines that show on a phone.
	maxSaid = 240
)

// Assigned returns the cards that somebody has, from all boards they see: the actor, or
// with person whoever the actor belongs to. Those in lists that mean done are only
// counted, unless list is one of them.
func (s *Service) Assigned(ctx context.Context, person bool, list core.ID) (all Assigned, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return all, err
	}
	all.Done = []DoneCards{} // it is always an array in the API
	who := a.Ref()
	if person {
		who = core.ActorRef{PersonID: a.PersonID}
	}
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		if all.Seq, err = s.journal.LastSeq(ctx, a.OwnerID); err != nil {
			return err
		}
		var in *core.ID
		if list != "" {
			l, err := s.store.List(ctx, a.PersonID, list.Clean())
			if err != nil {
				return err
			}
			in = &l.ID
		} else if all.Done, err = s.store.AssignedDone(ctx, a.PersonID, who); err != nil {
			return err
		}
		all.Cards, err = s.store.Assigned(ctx, a.PersonID, who, in, maxAssigned+1)
		return err
	})
	if len(all.Cards) > maxAssigned {
		all.Cards, all.More = all.Cards[:maxAssigned], true
	}
	for i := range all.Cards {
		switch m := all.Cards[i].LastComment; {
		case m == nil:
		case m.Author.Is(who):
			all.Cards[i].LastComment = nil
		default:
			m.Text = excerptOf(m.Text, maxSaid)
		}
	}
	return all, err
}
