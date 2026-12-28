package boards

import (
	"context"
	"slices"
	"strings"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

func (s *Service) Card(ctx context.Context, id core.ID) (v CardView, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return v, err
	}
	// Everything else on a card is small, but it can have any number of comments.
	c, err := s.card(ctx, a, id)
	if err != nil {
		return v, err
	}
	n, err := s.store.CommentsSize(ctx, c.ID)
	if err == nil {
		err = room.Take(ctx, n)
	}
	if err != nil {
		return v, err
	}
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		if v.Card, err = s.card(ctx, a, id); err != nil {
			return err
		}
		if v.Seq, err = s.journal.LastSeq(ctx, a.OwnerID); err != nil {
			return err
		}
		if v.Description, err = s.store.Description(ctx, v.Card.ID); err != nil {
			return err
		}
		l, err := s.store.List(ctx, a.PersonID, v.Card.ListID)
		if err != nil {
			return err
		}
		v.ListName = l.Name
		if v.Checklists, err = s.store.Checklists(ctx, v.Card.ID); err != nil {
			return err
		}
		if v.Items, err = s.store.Items(ctx, v.Card.ID); err != nil {
			return err
		}
		if v.Links, err = s.store.Links(ctx, v.Card.ID); err != nil {
			return err
		}
		if v.Comments, err = s.store.Comments(ctx, v.Card.ID); err != nil {
			return err
		}
		v.History, err = s.store.History(ctx, v.Card.ID, "", HistoryPage)
		return err
	})
	return v, err
}

// History returns older entries, starting after the one with ID before.
func (s *Service) History(ctx context.Context, card, before core.ID) ([]HistoryEntry, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return nil, err
	}
	c, err := s.card(ctx, a, card)
	if err != nil {
		return nil, err
	}
	return s.store.History(ctx, c.ID, before, HistoryPage)
}

// PreviousDescription returns the description kept with a history entry.
func (s *Service) PreviousDescription(ctx context.Context, entry core.ID) (Description, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return Description{}, err
	}
	card, text, err := s.store.PreviousDescription(ctx, a.PersonID, entry)
	return Description{CardID: card, Text: text}, err
}

type NewCard struct {
	Board       core.ID // only needed when the list is given by name
	ID          *core.ID
	Title       string
	Description string
	Assignee    string // as in Assign
	Placement   Placement
}

func (s *Service) CreateCard(ctx context.Context, list core.ID, n NewCard) (c Card, err error) {
	id, err := core.OrNew(n.ID)
	if err != nil {
		return c, err
	}
	title, err := line("The title", n.Title, maxTitle)
	if err != nil {
		return c, err
	}
	if err := length("The description", n.Description, maxDescription); err != nil {
		return c, err
	}
	err = s.write(ctx, "card.created", func(ctx context.Context, w *write) error {
		board := n.Board
		if board != "" {
			b, err := w.activeBoard(ctx, board)
			if err != nil {
				return err
			}
			board = b.ID
		}
		l, err := w.listOn(ctx, board, list)
		if err != nil {
			return err
		}
		if board != "" && l.BoardID != board {
			return core.Invalid("That list isn’t on this board.")
		}
		now := core.Now()
		c = Card{ID: id, BoardID: l.BoardID, ListID: l.ID, Title: title, HasDescription: n.Description != "", CreatedAt: now, InListSince: now}
		if c.Position, err = s.cardPosition(ctx, w.actor, l.ID, id, n.Placement); err != nil {
			return err
		}
		if c.Assignee, err = w.somebody(ctx, c.BoardID, n.Assignee); err != nil {
			return err
		}
		if c.Assignee != nil {
			c.AssignedAt = &now
		}
		w.card = c.ID
		if c.Code, err = s.store.InsertCard(ctx, c, n.Description); err != nil {
			return err
		}
		if n.ID != nil {
			if err := unused(s.store.CardLeftovers(ctx, id)); err != nil {
				return err
			}
		}
		w.unsaid += int64(len(n.Description)) // the event only tells that there is one
		w.setCard(c)
		if err := w.history(ctx, c.ID, "added this card", nil); err != nil || c.Assignee == nil {
			return err
		}
		return w.history(ctx, c.ID, w.assigned(nil, c.Assignee), nil)
	})
	return c, err
}

// cardPosition returns the position for a card placed in a list. card itself
// is ignored when it is already there.
func (s *Service) cardPosition(ctx context.Context, by core.Actor, list, card core.ID, p Placement) (string, error) {
	if err := p.check(); err != nil {
		return "", err
	}
	var a, b string
	var err error
	switch {
	case p.After != nil:
		prev, err := s.card(ctx, by, *p.After)
		if err != nil && core.KindOf(err) != core.KindNotFound {
			return "", err
		}
		if err != nil || prev.ListID != list || prev.ArchivedAt != nil || prev.ID == card {
			return "", core.Invalid("The card to place it after isn’t in that list.")
		}
		a = prev.Position
		b, err = s.store.CardPositionAfter(ctx, list, a, card)
		if err != nil {
			return "", err
		}
	case p.First:
		b, err = s.store.CardPositionAfter(ctx, list, "", card)
	default:
		a, err = s.store.LastCardPosition(ctx, list, card)
	}
	if err != nil {
		return "", err
	}
	return between(a, b)
}

type CardPatch struct {
	Title       *string
	Description *string
	Replace     []Replacement // in the description, instead of all of it
}

// Replacement swaps one piece of a description. It fails when that piece isn't
// there exactly once, so that nobody's change in the meantime gets lost.
type Replacement struct {
	Old string `json:"old" minLength:"1" jsonschema:"exact text that is in the description once" doc:"Exact text that is in the description once"`
	New string `json:"new" doc:"What to put there. Empty takes it out"`
}

func (r Replacement) in(text string) (string, error) {
	if r.Old == "" {
		return "", core.Invalid("Say which text to replace.")
	}
	switch n := strings.Count(text, r.Old); n {
	case 0:
		return "", core.Conflict("The description doesn’t have the text “%s”. It may have changed, so read the card again.", short(r.Old))
	case 1:
		return strings.Replace(text, r.Old, r.New, 1), nil
	default:
		return "", core.Conflict("The description has the text “%s” %d times. Give more of the text around it.", short(r.Old), n)
	}
}

func (s *Service) UpdateCard(ctx context.Context, id core.ID, p CardPatch) (c Card, err error) {
	err = s.write(ctx, "card.updated", func(ctx context.Context, w *write) error {
		if c, err = w.activeCard(ctx, id); err != nil {
			return err
		}
		if p.Title != nil {
			title, err := line("The title", *p.Title, maxTitle)
			if err != nil {
				return err
			}
			if title != c.Title {
				was := c.Title
				c.Title = title
				if err := s.store.UpdateCard(ctx, c); err != nil {
					return err
				}
				if err := w.history(ctx, c.ID, "renamed this card from “"+short(was)+"”", nil); err != nil {
					return err
				}
			}
		}
		if len(p.Replace) > 0 {
			if p.Description != nil {
				return core.Invalid("Give a new description or what to replace in it, not both.")
			}
			text, err := s.store.Description(ctx, c.ID)
			if err != nil {
				return err
			}
			for _, r := range p.Replace {
				if text, err = r.in(text); err != nil {
					return err
				}
			}
			p.Description = &text
		}
		if p.Description != nil {
			if err := w.describe(ctx, &c, *p.Description, ""); err != nil {
				return err
			}
		}
		if len(w.changes) > 0 {
			w.setCard(c)
		}
		return nil
	})
	return c, err
}

// describe changes a card's description and keeps the earlier one, up to a number
// of them.
func (w *write) describe(ctx context.Context, c *Card, text, verb string) error {
	if err := length("The description", text, maxDescription); err != nil {
		return err
	}
	was, err := w.s.store.Description(ctx, c.ID)
	if err != nil || was == text {
		return err
	}
	if err := w.s.store.SetDescription(ctx, c.ID, text); err != nil {
		return err
	}
	c.HasDescription = text != ""
	w.set("description", c.ID, Description{CardID: c.ID, Text: text})
	w.excerpt = changedPart(was, text)
	var previous *string
	switch {
	case was == "":
		verb = cmpOr(verb, "added a description")
	case text == "":
		verb, previous = cmpOr(verb, "removed the description"), &was
	default:
		verb, previous = cmpOr(verb, "changed the description"), &was
	}
	if err := w.history(ctx, c.ID, verb, previous); err != nil || previous == nil {
		return err
	}
	return w.s.store.ForgetDescriptions(ctx, c.ID, KeptDescriptions)
}

func cmpOr(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

// RestoreDescription brings back the description kept with a history entry.
func (s *Service) RestoreDescription(ctx context.Context, entry core.ID) (c Card, err error) {
	err = s.write(ctx, "card.updated", func(ctx context.Context, w *write) error {
		card, text, err := s.store.PreviousDescription(ctx, w.person, entry)
		if err != nil {
			return err
		}
		if c, err = w.activeCard(ctx, card); err != nil {
			return err
		}
		if err := w.describe(ctx, &c, text, "restored an earlier description"); err != nil {
			return err
		}
		if len(w.changes) > 0 {
			w.setCard(c)
		}
		return nil
	})
	return c, err
}

// MoveCard moves a card to another list of the same board, or within its own
// list when none is given.
func (s *Service) MoveCard(ctx context.Context, id, list core.ID, to Placement) (c Card, err error) {
	err = s.write(ctx, "card.moved", func(ctx context.Context, w *write) error {
		if c, err = w.activeCard(ctx, id); err != nil {
			return err
		}
		board, ref := c.BoardID, list
		if ref == "" {
			ref = c.ListID
		}
		l, err := w.listOn(ctx, board, ref)
		if err != nil {
			return err
		}
		if l.BoardID != board {
			return core.Invalid("Cards can only move to a list on the same board.")
		}
		if to.After != nil {
			after, err := s.cardID(ctx, w.owner, *to.After)
			if err != nil {
				return err
			}
			if after == c.ID {
				return nil
			}
			to.After = &after
		}
		if c.Position, err = s.cardPosition(ctx, w.actor, l.ID, c.ID, to); err != nil {
			return err
		}
		moved := c.ListID != l.ID
		if moved {
			was, err := s.store.List(ctx, w.person, c.ListID)
			if err != nil {
				return err
			}
			w.from = &core.ListRef{ID: was.ID, Name: was.Name}
			c.InListSince = core.Now()
		}
		c.ListID = l.ID
		if err := s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		w.setCard(c)
		if moved {
			return w.history(ctx, c.ID, "moved this card to "+l.Name, nil)
		}
		return nil
	})
	return c, err
}

func (s *Service) ArchiveCard(ctx context.Context, id core.ID) error {
	return s.write(ctx, "card.archived", func(ctx context.Context, w *write) error {
		c, err := w.activeCard(ctx, id)
		if err != nil {
			return err
		}
		c.ArchivedAt = ptr(core.Now())
		w.setCard(c)
		if err := s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, "archived this card", nil)
	})
}

// RestoreCard puts a card back at the end of its list. When that list is gone
// from the board, the card goes to the first list.
func (s *Service) RestoreCard(ctx context.Context, id core.ID) error {
	return s.write(ctx, "card.restored", func(ctx context.Context, w *write) error {
		c, err := s.card(ctx, w.actor, id)
		if err != nil || c.ArchivedAt == nil {
			return err
		}
		w.card, w.title, w.code, w.list = c.ID, c.Title, c.Code, c.ListID
		if err := w.homeBoard(ctx, c.BoardID); err != nil {
			return err
		}
		lists, err := s.store.Lists(ctx, c.BoardID)
		if err != nil {
			return err
		}
		if !slices.ContainsFunc(lists, func(l List) bool { return l.ID == c.ListID }) {
			if len(lists) == 0 {
				pos, err := between("", "")
				if err != nil {
					return err
				}
				l := List{ID: core.NewID(), BoardID: c.BoardID, Name: firstLists[0], Color: "none", Position: pos}
				if err := s.store.InsertList(ctx, l); err != nil {
					return err
				}
				w.set("list", l.ID, l)
				lists = []List{l}
			}
			c.ListID = lists[0].ID
		}
		if c.Position, err = s.cardPosition(ctx, w.actor, c.ListID, c.ID, Placement{}); err != nil {
			return err
		}
		c.ArchivedAt, c.InListSince = nil, core.Now()
		w.setCard(c)
		if err := s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, "restored this card", nil)
	})
}

func (s *Service) DeleteCard(ctx context.Context, id core.ID) error {
	return s.write(ctx, "card.deleted", func(ctx context.Context, w *write) error {
		c, err := s.card(ctx, w.actor, id)
		if err != nil {
			return err
		}
		if _, err := w.enter(ctx, c.BoardID); err != nil {
			return err
		}
		if c.ArchivedAt == nil {
			return core.Conflict(archiveFirst)
		}
		w.card, w.title, w.code, w.list = c.ID, c.Title, c.Code, c.ListID
		w.gone("card", c.ID)
		w.tell("deleted this card")
		return s.store.DeleteCard(ctx, c.ID)
	})
}

// Checklists

// recount updates the checklist numbers on the front of a card.
func (w *write) recount(ctx context.Context, c Card) error {
	items, err := w.s.store.Items(ctx, c.ID)
	if err != nil {
		return err
	}
	done := 0
	for _, i := range items {
		if i.Done {
			done++
		}
	}
	if c.ItemsDone == done && c.ItemsTotal == len(items) {
		return nil
	}
	c.ItemsDone, c.ItemsTotal = done, len(items)
	w.setCard(c)
	return w.s.store.UpdateCard(ctx, c)
}

func (s *Service) CreateChecklist(ctx context.Context, card core.ID, chosen *core.ID, name string) (k Checklist, err error) {
	id, err := core.OrNew(chosen)
	if err != nil {
		return k, err
	}
	if name, err = line("The checklist name", name, maxName); err != nil {
		return k, err
	}
	err = s.write(ctx, "checklist.created", func(ctx context.Context, w *write) error {
		c, err := w.activeCard(ctx, card)
		if err != nil {
			return err
		}
		all, err := s.store.Checklists(ctx, c.ID)
		if err != nil {
			return err
		}
		last := ""
		if len(all) > 0 {
			last = all[len(all)-1].Position
		}
		k = Checklist{ID: id, CardID: c.ID, Name: name}
		if k.Position, err = between(last, ""); err != nil {
			return err
		}
		if err := s.store.InsertChecklist(ctx, k); err != nil {
			return err
		}
		w.set("checklist", k.ID, k)
		return w.history(ctx, c.ID, "added the checklist "+short(k.Name), nil)
	})
	return k, err
}

func (s *Service) RenameChecklist(ctx context.Context, id core.ID, name string) (k Checklist, err error) {
	if name, err = line("The checklist name", name, maxName); err != nil {
		return k, err
	}
	err = s.write(ctx, "checklist.updated", func(ctx context.Context, w *write) error {
		if k, err = s.store.Checklist(ctx, w.person, id); err != nil {
			return err
		}
		if _, err := w.activeCard(ctx, k.CardID); err != nil || k.Name == name {
			return err
		}
		was := k.Name
		k.Name = name
		w.set("checklist", k.ID, k)
		if err := s.store.UpdateChecklist(ctx, k); err != nil {
			return err
		}
		return w.history(ctx, k.CardID, "renamed the checklist "+short(was)+" to "+short(name), nil)
	})
	return k, err
}

func (s *Service) DeleteChecklist(ctx context.Context, id core.ID) error {
	return s.write(ctx, "checklist.deleted", func(ctx context.Context, w *write) error {
		k, err := s.store.Checklist(ctx, w.person, id)
		if err != nil {
			return err
		}
		c, err := w.activeCard(ctx, k.CardID)
		if err != nil {
			return err
		}
		items, err := s.store.Items(ctx, c.ID)
		if err != nil {
			return err
		}
		if err := s.store.DeleteChecklist(ctx, k.ID); err != nil {
			return err
		}
		w.gone("checklist", k.ID)
		for _, i := range items {
			if i.ChecklistID == k.ID {
				w.gone("item", i.ID)
			}
		}
		if err := w.recount(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, "removed the checklist "+short(k.Name), nil)
	})
}

func (s *Service) CreateItem(ctx context.Context, checklist core.ID, chosen *core.ID, text string) (i Item, err error) {
	id, err := core.OrNew(chosen)
	if err != nil {
		return i, err
	}
	if text, err = line("The item", text, maxItem); err != nil {
		return i, err
	}
	err = s.write(ctx, "item.created", func(ctx context.Context, w *write) error {
		k, err := s.store.Checklist(ctx, w.person, checklist)
		if err != nil {
			return err
		}
		c, err := w.activeCard(ctx, k.CardID)
		if err != nil {
			return err
		}
		items, err := s.store.Items(ctx, c.ID)
		if err != nil {
			return err
		}
		last := ""
		for _, x := range items {
			if x.ChecklistID == k.ID {
				last = max(last, x.Position)
			}
		}
		i = Item{ID: id, ChecklistID: k.ID, CardID: c.ID, Text: text}
		if i.Position, err = between(last, ""); err != nil {
			return err
		}
		if err := s.store.InsertItem(ctx, i); err != nil {
			return err
		}
		w.set("item", i.ID, i)
		if err := w.recount(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, "added “"+short(text)+"” to "+short(k.Name), nil)
	})
	return i, err
}

type ItemPatch struct {
	Text *string
	Done *bool
}

func (s *Service) UpdateItem(ctx context.Context, id core.ID, p ItemPatch) (i Item, err error) {
	err = s.write(ctx, "item.updated", func(ctx context.Context, w *write) error {
		if i, err = s.store.Item(ctx, w.person, id); err != nil {
			return err
		}
		c, err := w.activeCard(ctx, i.CardID)
		if err != nil {
			return err
		}
		was := i
		if p.Text != nil {
			if i.Text, err = line("The item", *p.Text, maxItem); err != nil {
				return err
			}
		}
		if p.Done != nil {
			i.Done = *p.Done
		}
		if i == was {
			return nil
		}
		if err := s.store.UpdateItem(ctx, i); err != nil {
			return err
		}
		w.set("item", i.ID, i)
		if err := w.recount(ctx, c); err != nil {
			return err
		}
		if i.Text != was.Text {
			if err := w.history(ctx, c.ID, "changed the item “"+short(was.Text)+"” to “"+short(i.Text)+"”", nil); err != nil {
				return err
			}
		}
		if i.Done != was.Done {
			verb := "unticked"
			if i.Done {
				verb = "ticked"
			}
			return w.history(ctx, c.ID, verb+" “"+short(i.Text)+"”", nil)
		}
		return nil
	})
	return i, err
}

func (s *Service) DeleteItem(ctx context.Context, id core.ID) error {
	return s.write(ctx, "item.deleted", func(ctx context.Context, w *write) error {
		i, err := s.store.Item(ctx, w.person, id)
		if err != nil {
			return err
		}
		c, err := w.activeCard(ctx, i.CardID)
		if err != nil {
			return err
		}
		if err := s.store.DeleteItem(ctx, i.ID); err != nil {
			return err
		}
		w.gone("item", i.ID)
		if err := w.recount(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, "removed the item “"+short(i.Text)+"”", nil)
	})
}

// Comments

func comment(text string) (string, error) {
	if text = strings.TrimSpace(text); text == "" {
		return "", core.Invalid("The comment can’t be empty.")
	}
	return text, length("The comment", text, maxComment)
}

func (s *Service) CreateComment(ctx context.Context, card core.ID, chosen *core.ID, text string) (m Comment, err error) {
	id, err := core.OrNew(chosen)
	if err != nil {
		return m, err
	}
	if text, err = comment(text); err != nil {
		return m, err
	}
	err = s.write(ctx, "comment.created", func(ctx context.Context, w *write) error {
		c, err := w.activeCard(ctx, card)
		if err != nil {
			return err
		}
		m = Comment{ID: id, CardID: c.ID, Author: w.actor.Ref(), Text: text, CreatedAt: core.Now()}
		if err := s.store.InsertComment(ctx, m); err != nil {
			return err
		}
		c.Comments++
		w.comment, w.excerpt = m.ID, excerpt(m.Text)
		w.set("comment", m.ID, m)
		w.setCard(c)
		if err := s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, "commented", nil)
	})
	return m, err
}

func (s *Service) UpdateComment(ctx context.Context, id core.ID, text string) (m Comment, err error) {
	if text, err = comment(text); err != nil {
		return m, err
	}
	err = s.write(ctx, "comment.updated", func(ctx context.Context, w *write) error {
		if m, err = s.store.Comment(ctx, w.person, id); err != nil {
			return err
		}
		if _, err := w.activeCard(ctx, m.CardID); err != nil {
			return err
		}
		if m.Author.PersonID != w.person {
			return core.Forbidden("Only %s can edit this comment.", cmpOr(m.Author.For, m.Author.Name))
		}
		if m.Text == text {
			return nil
		}
		m.Text, m.EditedAt = text, ptr(core.Now())
		w.comment, w.excerpt = m.ID, excerpt(m.Text)
		w.set("comment", m.ID, m)
		if err := s.store.UpdateComment(ctx, m); err != nil {
			return err
		}
		return w.history(ctx, m.CardID, "edited a comment"+w.by(m.Author), nil)
	})
	return m, err
}

func (s *Service) DeleteComment(ctx context.Context, id core.ID) error {
	return s.write(ctx, "comment.deleted", func(ctx context.Context, w *write) error {
		m, err := s.store.Comment(ctx, w.person, id)
		if err != nil {
			return err
		}
		c, err := w.activeCard(ctx, m.CardID)
		if err != nil {
			return err
		}
		if m.Author.PersonID != w.person && w.role != core.Admin {
			return core.Forbidden("Only %s or an admin of this board can delete this comment.", cmpOr(m.Author.For, m.Author.Name))
		}
		if err := s.store.DeleteComment(ctx, m.ID); err != nil {
			return err
		}
		c.Comments--
		w.comment = m.ID
		w.gone("comment", m.ID)
		w.setCard(c)
		if err := s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, "deleted a comment"+w.by(m.Author), nil)
	})
}

// Attachments belong to their own module. It calls these inside its own
// transaction, so the file, the card and its history change together.

// FileAttached records a new file on a card. change describes the file.
func (s *Service) FileAttached(ctx context.Context, card core.ID, name string, change core.Change) error {
	return s.file(ctx, "attachment.created", card, 1, "attached "+short(name), change)
}

// FileRemoved records that a file is gone from a card.
func (s *Service) FileRemoved(ctx context.Context, card core.ID, name string, change core.Change) error {
	return s.file(ctx, "attachment.deleted", card, -1, "removed "+short(name), change)
}

func (s *Service) file(ctx context.Context, event string, card core.ID, delta int, text string, change core.Change) error {
	return s.write(ctx, event, func(ctx context.Context, w *write) error {
		c, err := w.activeCard(ctx, card)
		if err != nil {
			return err
		}
		c.Attachments += delta
		w.changes = append(w.changes, change)
		w.setCard(c)
		if err := s.store.UpdateCard(ctx, c); err != nil {
			return err
		}
		return w.history(ctx, c.ID, text, nil)
	})
}

// CheckCard returns the ID of a card, and fails unless the actor can change it.
func (s *Service) CheckCard(ctx context.Context, ref core.ID) (core.ID, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return "", err
	}
	if err := a.MayChange(); err != nil {
		return "", err
	}
	w := s.newWrite(a, core.Write)
	c, err := w.activeCard(ctx, ref)
	return c.ID, err
}

// OwnsCard returns the ID of a card, and fails unless the actor can see it.
func (s *Service) OwnsCard(ctx context.Context, ref core.ID) (core.ID, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return "", err
	}
	c, err := s.card(ctx, a, ref)
	return c.ID, err
}

// ExistingCards returns which of the given cards have not been deleted.
func (s *Service) ExistingCards(ctx context.Context, ids []core.ID) ([]core.ID, error) {
	return s.store.ExistingCards(ctx, ids)
}

// by names somebody else, or an agent or script. What people do with their own things
// doesn't need it.
func (w *write) by(a core.ActorRef) string {
	if a.PersonID == w.person && !a.Automated {
		return ""
	}
	return " by " + a.To(w.person)
}

// short keeps names readable inside a history line.
func short(s string) string {
	r := []rune(s)
	if len(r) <= 80 {
		return s
	}
	return string(r[:79]) + "…"
}
