package boards

import (
	"cmp"
	"context"
	"maps"
	"slices"

	"github.com/ubermuda/boardie/internal/core"
)

// Whole is a board with what is archived on it too. Its cards are only named, because all of
// them together can be too much to hold in memory.
type Whole struct {
	Board
	People []Member
	Lists  []WholeList
}

type WholeList struct {
	List
	Cards []core.ID
}

// WholeCard is a card with all of its history.
type WholeCard struct {
	Card
	Description string
	Checklists  []Checklist
	Items       []Item
	Links       []Link
	Comments    []Comment
	History     []WholeEntry
}

// WholeEntry has the description from before the change, when that is still kept.
type WholeEntry struct {
	HistoryEntry
	Previous string
}

// Mine returns the boards that the actor is on, archived ones too.
func (s *Service) Mine(ctx context.Context) ([]core.ID, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return nil, err
	}
	all, err := s.store.BoardsOf(ctx, a.PersonID)
	return slices.Sorted(maps.Keys(all)), err
}

func (s *Service) Whole(ctx context.Context, id core.ID) (v Whole, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return v, err
	}
	return v, s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		if v.Board, _, err = s.store.Board(ctx, a.PersonID, id); err != nil {
			return err
		}
		if v.People, err = s.store.BoardPeople(ctx, id); err != nil {
			return err
		}
		lists, err := s.store.AllLists(ctx, id)
		if err != nil {
			return err
		}
		v.Lists = make([]WholeList, len(lists))
		for i, l := range lists {
			v.Lists[i].List = l
			if v.Lists[i].Cards, err = s.store.CardsIn(ctx, l.ID); err != nil {
				return err
			}
		}
		return nil
	})
}

func (s *Service) WholeCard(ctx context.Context, id core.ID) (v WholeCard, err error) {
	c, err := s.Card(ctx, id)
	if err != nil {
		return v, err
	}
	v = WholeCard{Card: c.Card, Description: c.Description, Checklists: c.Checklists, Items: c.Items, Links: c.Links, Comments: c.Comments}
	slices.SortStableFunc(v.Items, func(a, b Item) int { return cmp.Compare(a.Position, b.Position) })
	for page := c.History; len(page) > 0; {
		for _, h := range page {
			e := WholeEntry{HistoryEntry: h}
			if h.HasPrevious {
				d, err := s.PreviousDescription(ctx, h.ID)
				// A newer change can have pushed it out since.
				if err != nil && core.KindOf(err) != core.KindNotFound {
					return v, err
				}
				e.Previous = d.Text
			}
			v.History = append(v.History, e)
		}
		if len(page) < HistoryPage {
			break
		}
		if page, err = s.History(ctx, c.Card.ID, page[len(page)-1].ID); err != nil {
			return v, err
		}
	}
	slices.Reverse(v.History) // the oldest first, like the comments
	return v, nil
}
