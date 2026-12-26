package sqlite

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/sqlite/db"
)

var _ boards.Store = (*DB)(nil)

// each converts rows, and returns an empty slice instead of nil so that lists
// are never null in JSON.
func each[A, B any](rows []A, err error, f func(A) B) ([]B, error) {
	if err != nil {
		return nil, err
	}
	out := make([]B, len(rows))
	for i, r := range rows {
		out[i] = f(r)
	}
	return out, nil
}

func (d *DB) Boards(ctx context.Context, owner core.ID) ([]boards.BoardSummary, error) {
	rows, err := d.q(ctx).Boards(ctx, owner)
	if err != nil {
		return nil, err
	}
	out := make([]boards.BoardSummary, len(rows))
	for i, r := range rows {
		out[i].Board = boards.Board{ID: r.ID, Code: r.Code, Name: r.Name, Color: r.Color, CreatedAt: r.CreatedAt}
		if err := json.Unmarshal([]byte(r.CardsPerList), &out[i].CardsPerList); err != nil {
			return nil, err
		}
	}
	return out, nil
}

func (d *DB) Board(ctx context.Context, owner, id core.ID) (boards.Board, error) {
	r, err := d.q(ctx).Board(ctx, db.BoardParams{OwnerID: owner, ID: id})
	return boards.Board(r), translate(err, "board")
}

func (d *DB) BoardByCode(ctx context.Context, owner core.ID, code string) (core.ID, error) {
	id, err := d.q(ctx).BoardByCode(ctx, db.BoardByCodeParams{OwnerID: owner, Code: code})
	return id, translate(err, "board")
}

func (d *DB) ClaimCode(ctx context.Context, owner, board core.ID, code string) (core.ID, error) {
	return d.q(ctx).ClaimCode(ctx, db.ClaimCodeParams{OwnerID: owner, Code: code, BoardID: board})
}

func (d *DB) Codes(ctx context.Context, owner core.ID) ([]string, error) {
	return d.q(ctx).Codes(ctx, owner)
}

func (d *DB) InsertBoard(ctx context.Context, owner core.ID, b boards.Board) error {
	return translate(d.q(ctx).InsertBoard(ctx, db.InsertBoardParams{ID: b.ID, OwnerID: owner, Code: b.Code, Name: b.Name, Color: b.Color, CreatedAt: b.CreatedAt}), "board")
}

func (d *DB) UpdateBoard(ctx context.Context, b boards.Board) error {
	return d.q(ctx).UpdateBoard(ctx, db.UpdateBoardParams{ID: b.ID, Code: b.Code, Name: b.Name, Color: b.Color, ArchivedAt: b.ArchivedAt})
}

func (d *DB) DeleteBoard(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteBoard(ctx, id) }

func list(r db.List) boards.List {
	return boards.List{ID: r.ID, BoardID: r.BoardID, Name: r.Name, Color: r.Color, CardLimit: int(r.CardLimit), Collapsed: r.Collapsed, Position: r.Position, ArchivedAt: r.ArchivedAt}
}

func (d *DB) Lists(ctx context.Context, board core.ID) ([]boards.List, error) {
	rows, err := d.q(ctx).Lists(ctx, board)
	return each(rows, err, list)
}

func (d *DB) List(ctx context.Context, owner, id core.ID) (boards.List, error) {
	r, err := d.q(ctx).List(ctx, db.ListParams{OwnerID: owner, ID: id})
	return list(r), translate(err, "list")
}

func (d *DB) InsertList(ctx context.Context, l boards.List) error {
	return translate(d.q(ctx).InsertList(ctx, db.InsertListParams{ID: l.ID, BoardID: l.BoardID, Name: l.Name, Color: l.Color, CardLimit: int64(l.CardLimit), Collapsed: l.Collapsed, Position: l.Position}), "list")
}

func (d *DB) UpdateList(ctx context.Context, l boards.List) error {
	return d.q(ctx).UpdateList(ctx, db.UpdateListParams{ID: l.ID, Name: l.Name, Color: l.Color, CardLimit: int64(l.CardLimit), Collapsed: l.Collapsed, Position: l.Position, ArchivedAt: l.ArchivedAt})
}

func (d *DB) DeleteList(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteList(ctx, id) }

func card(r db.CardRow) boards.Card {
	return boards.Card{ID: r.ID, Code: r.Code, BoardID: r.BoardID, ListID: r.ListID, Title: r.Title, Position: r.Position, HasDescription: r.HasDescription,
		ItemsDone: int(r.ItemsDone), ItemsTotal: int(r.ItemsTotal), Comments: int(r.CommentCount), Attachments: int(r.AttachmentCount),
		CreatedAt: r.CreatedAt, ArchivedAt: r.ArchivedAt}
}

func (d *DB) Cards(ctx context.Context, board core.ID) ([]boards.Card, error) {
	rows, err := d.q(ctx).Cards(ctx, board)
	return each(rows, err, func(r db.CardsRow) boards.Card { return card(db.CardRow(r)) })
}

func (d *DB) Card(ctx context.Context, owner, id core.ID) (boards.Card, error) {
	r, err := d.q(ctx).Card(ctx, db.CardParams{OwnerID: owner, ID: id})
	return card(r), translate(err, "card")
}

func (d *DB) InsertCard(ctx context.Context, c boards.Card, description string) (code string, err error) {
	err = d.InTx(ctx, func(ctx context.Context) error {
		n, err := d.q(ctx).NextCardNumber(ctx, c.BoardID)
		if err != nil {
			return err
		}
		code = fmt.Sprintf("%s-%d", n.Code, n.LastCard)
		return d.q(ctx).InsertCard(ctx, db.InsertCardParams{ID: c.ID, BoardID: c.BoardID, ListID: c.ListID, Title: c.Title, Description: description, Position: c.Position, CreatedAt: c.CreatedAt, Number: n.LastCard})
	})
	return code, translate(err, "card")
}

func (d *DB) CardByCode(ctx context.Context, owner core.ID, board string, number int) (core.ID, error) {
	id, err := d.q(ctx).CardByCode(ctx, db.CardByCodeParams{OwnerID: owner, Code: board, Number: int64(number)})
	return id, translate(err, "card")
}

func (d *DB) UpdateCard(ctx context.Context, c boards.Card) error {
	return d.q(ctx).UpdateCard(ctx, db.UpdateCardParams{ID: c.ID, ListID: c.ListID, Title: c.Title, Position: c.Position,
		ItemsDone: int64(c.ItemsDone), ItemsTotal: int64(c.ItemsTotal), CommentCount: int64(c.Comments), AttachmentCount: int64(c.Attachments), ArchivedAt: c.ArchivedAt})
}

func (d *DB) DeleteCard(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteCard(ctx, id) }

func (d *DB) Description(ctx context.Context, card core.ID) (string, error) {
	s, err := d.q(ctx).Description(ctx, card)
	return s, translate(err, "card")
}

func (d *DB) SetDescription(ctx context.Context, card core.ID, text string) error {
	return d.q(ctx).SetDescription(ctx, db.SetDescriptionParams{ID: card, Description: text})
}

func (d *DB) CardPositionAfter(ctx context.Context, list core.ID, pos string, except core.ID) (string, error) {
	return d.q(ctx).CardPositionAfter(ctx, db.CardPositionAfterParams{ListID: list, Pos: pos, ID: except})
}

func (d *DB) LastCardPosition(ctx context.Context, list, except core.ID) (string, error) {
	return d.q(ctx).LastCardPosition(ctx, db.LastCardPositionParams{ListID: list, ID: except})
}

func (d *DB) FindCards(ctx context.Context, owner core.ID, board *core.ID, words []string, limit int) ([]boards.FoundCard, error) {
	all, err := json.Marshal(words)
	if err != nil {
		return nil, err
	}
	rows, err := d.q(ctx).FindCards(ctx, db.FindCardsParams{OwnerID: owner, Board: board, Words: string(all), Max: int64(limit)})
	return each(rows, err, func(r db.FindCardsRow) boards.FoundCard {
		c := boards.Card{ID: r.ID, Code: r.Code, BoardID: r.BoardID, ListID: r.ListID, Title: r.Title, Position: r.Position, HasDescription: r.HasDescription,
			ItemsDone: int(r.ItemsDone), ItemsTotal: int(r.ItemsTotal), Comments: int(r.CommentCount), Attachments: int(r.AttachmentCount), CreatedAt: r.CreatedAt}
		return boards.FoundCard{Card: c, ListName: r.ListName, BoardName: r.BoardName}
	})
}

func (d *DB) Descriptions(ctx context.Context, list core.ID) ([]boards.Description, error) {
	rows, err := d.q(ctx).Descriptions(ctx, list)
	return each(rows, err, func(r db.DescriptionsRow) boards.Description {
		return boards.Description{CardID: r.ID, Text: r.Description}
	})
}

func (d *DB) ListComments(ctx context.Context, list core.ID) ([]boards.Comment, error) {
	rows, err := d.q(ctx).ListComments(ctx, list)
	return each(rows, err, comment)
}

func (d *DB) DescriptionsSize(ctx context.Context, list core.ID) (int64, error) {
	return d.q(ctx).DescriptionsSize(ctx, list)
}

func (d *DB) ListCommentsSize(ctx context.Context, list core.ID) (int64, error) {
	return d.q(ctx).ListCommentsSize(ctx, list)
}

func (d *DB) CommentsSize(ctx context.Context, card core.ID) (int64, error) {
	return d.q(ctx).CommentsSize(ctx, card)
}

func (d *DB) ExistingCards(ctx context.Context, ids []core.ID) ([]core.ID, error) {
	return d.q(ctx).ExistingCards(ctx, ids)
}

func (d *DB) Checklists(ctx context.Context, card core.ID) ([]boards.Checklist, error) {
	rows, err := d.q(ctx).Checklists(ctx, card)
	return each(rows, err, func(r db.Checklist) boards.Checklist { return boards.Checklist(r) })
}

func (d *DB) Checklist(ctx context.Context, owner, id core.ID) (boards.Checklist, error) {
	r, err := d.q(ctx).Checklist(ctx, db.ChecklistParams{OwnerID: owner, ID: id})
	return boards.Checklist(r), translate(err, "checklist")
}

func (d *DB) InsertChecklist(ctx context.Context, c boards.Checklist) error {
	return translate(d.q(ctx).InsertChecklist(ctx, db.InsertChecklistParams(c)), "checklist")
}

func (d *DB) UpdateChecklist(ctx context.Context, c boards.Checklist) error {
	return d.q(ctx).UpdateChecklist(ctx, db.UpdateChecklistParams{ID: c.ID, Name: c.Name})
}

func (d *DB) DeleteChecklist(ctx context.Context, id core.ID) error {
	return d.q(ctx).DeleteChecklist(ctx, id)
}

func (d *DB) Items(ctx context.Context, card core.ID) ([]boards.Item, error) {
	rows, err := d.q(ctx).Items(ctx, card)
	return each(rows, err, func(r db.ChecklistItem) boards.Item { return boards.Item(r) })
}

func (d *DB) Item(ctx context.Context, owner, id core.ID) (boards.Item, error) {
	r, err := d.q(ctx).Item(ctx, db.ItemParams{OwnerID: owner, ID: id})
	return boards.Item(r), translate(err, "checklist item")
}

func (d *DB) InsertItem(ctx context.Context, i boards.Item) error {
	return translate(d.q(ctx).InsertItem(ctx, db.InsertItemParams(i)), "checklist item")
}

func (d *DB) UpdateItem(ctx context.Context, i boards.Item) error {
	return d.q(ctx).UpdateItem(ctx, db.UpdateItemParams{ID: i.ID, Text: i.Text, Done: i.Done})
}

func (d *DB) DeleteItem(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteItem(ctx, id) }

func comment(r db.Comment) boards.Comment {
	return boards.Comment{ID: r.ID, CardID: r.CardID, Author: core.ActorRef{Name: r.AuthorName, Automated: r.AuthorAutomated, AgentID: r.AuthorAgent, Color: r.AuthorColor, Icon: r.AuthorIcon}, Text: r.Text, CreatedAt: r.CreatedAt, EditedAt: r.EditedAt}
}

func (d *DB) Comments(ctx context.Context, card core.ID) ([]boards.Comment, error) {
	rows, err := d.q(ctx).Comments(ctx, card)
	return each(rows, err, comment)
}

func (d *DB) Comment(ctx context.Context, owner, id core.ID) (boards.Comment, error) {
	r, err := d.q(ctx).Comment(ctx, db.CommentParams{OwnerID: owner, ID: id})
	return comment(r), translate(err, "comment")
}

func (d *DB) InsertComment(ctx context.Context, c boards.Comment) error {
	return translate(d.q(ctx).InsertComment(ctx, db.InsertCommentParams{ID: c.ID, CardID: c.CardID, AuthorName: c.Author.Name, AuthorAutomated: c.Author.Automated, AuthorAgent: c.Author.AgentID, AuthorColor: c.Author.Color, AuthorIcon: c.Author.Icon, Text: c.Text, CreatedAt: c.CreatedAt}), "comment")
}

func (d *DB) UpdateComment(ctx context.Context, c boards.Comment) error {
	return d.q(ctx).UpdateComment(ctx, db.UpdateCommentParams{ID: c.ID, Text: c.Text, EditedAt: c.EditedAt})
}

func (d *DB) DeleteComment(ctx context.Context, id core.ID) error {
	return d.q(ctx).DeleteComment(ctx, id)
}

func (d *DB) History(ctx context.Context, card, before core.ID, limit int) ([]boards.HistoryEntry, error) {
	p := db.HistoryParams{CardID: card, Max: int64(limit)}
	if before != "" {
		p.Before = &before
	}
	rows, err := d.q(ctx).History(ctx, p)
	return each(rows, err, func(r db.HistoryRow) boards.HistoryEntry {
		return boards.HistoryEntry{ID: r.ID, CardID: r.CardID, Actor: core.ActorRef{Name: r.ActorName, Automated: r.ActorAutomated}, Text: r.Text, At: r.At, HasPrevious: r.HasPrevious}
	})
}

func (d *DB) InsertHistory(ctx context.Context, h boards.HistoryEntry, previous *string) error {
	return d.q(ctx).InsertHistory(ctx, db.InsertHistoryParams{ID: h.ID, CardID: h.CardID, ActorName: h.Actor.Name, ActorAutomated: h.Actor.Automated, Text: h.Text, At: h.At, PreviousDescription: previous})
}

func (d *DB) ForgetDescriptions(ctx context.Context, card core.ID, keep int) error {
	return d.q(ctx).ForgetDescriptions(ctx, db.ForgetDescriptionsParams{CardID: card, Keep: int64(keep)})
}

func (d *DB) PreviousDescription(ctx context.Context, owner, entry core.ID) (core.ID, string, error) {
	r, err := d.q(ctx).PreviousDescription(ctx, db.PreviousDescriptionParams{OwnerID: owner, ID: entry})
	if err != nil {
		return "", "", translate(err, "earlier description")
	}
	return r.CardID, *r.PreviousDescription, nil
}

func (d *DB) Archived(ctx context.Context, owner core.ID, kind string, before time.Time, limit int) ([]boards.ArchivedItem, error) {
	rows, err := d.q(ctx).Archived(ctx, db.ArchivedParams{OwnerID: owner, OnlyKind: kind, Before: &before, Max: int64(limit)})
	out, err := each(rows, err, func(r db.ArchivedRow) boards.ArchivedItem {
		return boards.ArchivedItem{Type: r.Kind, ID: r.ID, Code: r.Code, Name: r.Name, BoardID: r.BoardID, BoardName: r.BoardName, ListName: r.ListName, Count: int(r.Count), Earlier: int(r.Earlier), ArchivedAt: *r.ArchivedAt}
	})
	for i, r := range rows {
		if err := json.Unmarshal([]byte(r.EarlierNames), &out[i].EarlierNames); err != nil {
			return nil, err
		}
	}
	return out, err
}
