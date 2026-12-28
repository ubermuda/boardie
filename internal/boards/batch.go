package boards

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

const (
	maxBatch = 100
	maxFound = 25
	maxWords = 10
)

// CardChange is all that can be done to one card in a batch. Whatever is empty
// stays as it is.
type CardChange struct {
	Card core.ID
	CardPatch
	List     core.ID   // where it moves, by ID or name
	To       Placement // without List, a place in its own list
	Assignee *string   // as in Assign
	Comment  *string
}

// ChangedCard is a card after a batch.
type ChangedCard struct {
	Card     Card      `json:"card"`
	ListName string    `json:"listName"`
	Comments []Comment `json:"comments,omitempty" doc:"Those that were added"`
}

// UpdateCards changes several cards together, in order: either everything is
// saved, or nothing. Each part is a change of its own, with its history and its
// event, so whoever follows the board sees the same as when they come one by one.
func (s *Service) UpdateCards(ctx context.Context, all []CardChange) (out []ChangedCard, err error) {
	if len(all) == 0 || len(all) > maxBatch {
		return nil, core.Invalid("Give between 1 and %d cards.", maxBatch)
	}
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return nil, err
	}
	s = s.once()
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		at := map[core.ID]int{}
		for _, ch := range all {
			c, said, err := s.updateOne(ctx, ch)
			var known *core.Error
			if errors.As(err, &known) && len(all) > 1 {
				return &core.Error{Kind: known.Kind, Message: string(ch.Card) + ": " + known.Message + " No card was changed."}
			}
			if err != nil {
				return err
			}
			i, again := at[c]
			if !again {
				i = len(out)
				at[c] = i
				out = append(out, ChangedCard{Card: Card{ID: c}})
			}
			if said != nil {
				out[i].Comments = append(out[i].Comments, *said)
			}
		}
		// A later change can be about the same card, so they are read at the end.
		for i := range out {
			c, err := s.store.Card(ctx, a.PersonID, out[i].Card.ID)
			if err != nil {
				return err
			}
			l, err := s.store.List(ctx, a.PersonID, c.ListID)
			if err != nil {
				return err
			}
			out[i].Card, out[i].ListName = c, l.Name
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return out, nil
}

// ChangeCard is UpdateCards for one card.
func (s *Service) ChangeCard(ctx context.Context, ch CardChange) (Card, error) {
	all, err := s.UpdateCards(ctx, []CardChange{ch})
	if err != nil {
		return Card{}, err
	}
	return all[0].Card, nil
}

// CreateFullChecklist adds a checklist with its items: either all of it is saved, or
// nothing. Like in UpdateCards, each part is a change of its own.
func (s *Service) CreateFullChecklist(ctx context.Context, card core.ID, name string, texts []string) (k Checklist, items []Item, err error) {
	// Everybody else's changes wait for it.
	if len(texts) > maxBatch {
		return k, nil, core.Invalid("Give at most %d items. Add the others one by one afterwards.", maxBatch)
	}
	s = s.once()
	err = s.tx.InTx(ctx, func(ctx context.Context) error {
		if k, err = s.CreateChecklist(ctx, card, nil, name); err != nil {
			return err
		}
		for n, text := range texts {
			i, err := s.CreateItem(ctx, k.ID, nil, text)
			var known *core.Error
			if errors.As(err, &known) {
				return &core.Error{Kind: known.Kind, Message: fmt.Sprintf("Item %d: %s The checklist was not added.", n+1, known.Message)}
			}
			if err != nil {
				return err
			}
			items = append(items, i)
		}
		return nil
	})
	if err != nil {
		return Checklist{}, nil, err
	}
	return k, items, nil
}

// once is a service for one batch, which takes the lock and reads each board and
// list a single time. That holds because a batch changes only cards, and nobody
// else can change anything while it has the lock.
func (s *Service) once() *Service {
	return &Service{
		store:   &onceStore{Store: s.store, board: map[core.ID]seenBoard{}, lists: map[core.ID][]List{}, list: map[core.ID]List{}},
		tx:      s.tx,
		journal: &onceJournal{Journal: s.journal},
		Text:    s.Text,
	}
}

type seenBoard struct {
	Board
	role core.Role
}

type onceStore struct {
	Store
	board map[core.ID]seenBoard
	lists map[core.ID][]List // by board
	list  map[core.ID]List
}

func (o *onceStore) Board(ctx context.Context, person, id core.ID) (Board, core.Role, error) {
	b, err := remember(o.board, id, func() (seenBoard, error) {
		b, role, err := o.Store.Board(ctx, person, id)
		return seenBoard{b, role}, err
	})
	return b.Board, b.role, err
}

func (o *onceStore) Lists(ctx context.Context, board core.ID) ([]List, error) {
	return remember(o.lists, board, func() ([]List, error) { return o.Store.Lists(ctx, board) })
}

func (o *onceStore) List(ctx context.Context, person, id core.ID) (List, error) {
	return remember(o.list, id, func() (List, error) { return o.Store.List(ctx, person, id) })
}

func remember[T any](known map[core.ID]T, id core.ID, read func() (T, error)) (T, error) {
	if v, ok := known[id]; ok {
		return v, nil
	}
	v, err := read()
	if err == nil {
		known[id] = v
	}
	return v, err
}

type onceJournal struct {
	core.Journal
	locked bool
}

func (o *onceJournal) Lock(ctx context.Context, owner core.ID) error {
	if o.locked {
		return nil
	}
	err := o.Journal.Lock(ctx, owner)
	o.locked = err == nil
	return err
}

func (s *Service) updateOne(ctx context.Context, ch CardChange) (id core.ID, said *Comment, err error) {
	edit := ch.Title != nil || ch.Description != nil || len(ch.Replace) > 0
	move := ch.List != "" || ch.To != Placement{}
	if !edit && !move && ch.Assignee == nil && ch.Comment == nil {
		return "", nil, core.Invalid("Say what to change.")
	}
	if edit {
		c, err := s.UpdateCard(ctx, ch.Card, ch.CardPatch)
		if err != nil {
			return "", nil, err
		}
		id = c.ID
	}
	if move {
		c, err := s.MoveCard(ctx, ch.Card, ch.List, ch.To)
		if err != nil {
			return "", nil, err
		}
		id = c.ID
	}
	if ch.Assignee != nil {
		c, err := s.Assign(ctx, ch.Card, *ch.Assignee)
		if err != nil {
			return "", nil, err
		}
		id = c.ID
	}
	if ch.Comment != nil {
		m, err := s.CreateComment(ctx, ch.Card, nil, *ch.Comment)
		if err != nil {
			return "", nil, err
		}
		id, said = m.CardID, &m
	}
	return id, said, nil
}

// FindCards looks for cards that have every word of a text somewhere: in the
// title, the description, a comment or a checklist. board is optional.
func (s *Service) FindCards(ctx context.Context, board core.ID, text string) (f Found, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return f, err
	}
	if text, err = line("The text to find", text, maxName); err != nil {
		return f, err
	}
	words := strings.Fields(strings.ToLower(text))
	if len(words) > maxWords {
		return f, core.Invalid("Use at most %d words.", maxWords)
	}
	leave, err := s.searches.Enter(ctx, room.Whose(a), 1)
	if err != nil {
		return f, err
	}
	defer leave()
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		var on *core.ID
		if board != "" {
			b, _, err := s.board(ctx, a, board)
			if err != nil {
				return err
			}
			on = &b.ID
		}
		f.Cards, err = s.store.FindCards(ctx, a.PersonID, on, words, maxFound+1)
		return err
	})
	if len(f.Cards) > maxFound {
		f.Cards, f.More = f.Cards[:maxFound], true
	}
	return f, err
}
