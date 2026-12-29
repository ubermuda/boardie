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

func (d *DB) Boards(ctx context.Context, person core.ID) ([]boards.BoardSummary, error) {
	rows, err := d.q(ctx).Boards(ctx, person)
	if err != nil {
		return nil, err
	}
	out := make([]boards.BoardSummary, len(rows))
	for i, r := range rows {
		out[i].Board = boards.Board{ID: r.ID, Code: r.Code, Name: r.Name, Color: r.Color, CreatedAt: r.CreatedAt}
		out[i].Role = core.Role(r.Role)
		out[i].Place = int(r.Place)
		if err := json.Unmarshal([]byte(r.CardsPerList), &out[i].CardsPerList); err != nil {
			return nil, err
		}
	}
	return out, nil
}

func (d *DB) Board(ctx context.Context, person, id core.ID) (boards.Board, core.Role, error) {
	r, err := d.q(ctx).Board(ctx, db.BoardParams{PersonID: person, ID: id})
	return boards.Board{ID: r.ID, Code: r.Code, Name: r.Name, Color: r.Color, CreatedAt: r.CreatedAt, ArchivedAt: r.ArchivedAt}, core.Role(r.Role), translate(err, "board")
}

func member(role string, p db.Person) boards.Member {
	return boards.Member{PersonRef: personRef(p), Role: core.Role(role), Invited: p.InviteHash != nil && p.LastActiveAt == nil}
}

func (d *DB) BoardPeople(ctx context.Context, board core.ID) ([]boards.Member, error) {
	rows, err := d.q(ctx).BoardPeople(ctx, board)
	return each(rows, err, func(r db.BoardPeopleRow) boards.Member { return member(r.Role, r.Person) })
}

func (d *DB) AllBoardPeople(ctx context.Context, person core.ID) (map[core.ID][]boards.Member, error) {
	rows, err := d.q(ctx).AllBoardPeople(ctx, person)
	out := map[core.ID][]boards.Member{}
	for _, r := range rows {
		out[r.BoardID] = append(out[r.BoardID], member(r.Role, r.Person))
	}
	return out, err
}

func (d *DB) BoardsOf(ctx context.Context, person core.ID) (map[core.ID]bool, error) {
	rows, err := d.q(ctx).BoardsOf(ctx, person)
	out := map[core.ID]bool{}
	for _, r := range rows {
		out[r.BoardID] = r.Alone
	}
	return out, err
}

func (d *DB) SetBoardPerson(ctx context.Context, board, person core.ID, role core.Role) error {
	return d.q(ctx).SetBoardPerson(ctx, db.SetBoardPersonParams{BoardID: board, PersonID: person, Role: string(role)})
}

func (d *DB) PlaceBoard(ctx context.Context, board, person core.ID, place int) error {
	return d.q(ctx).PlaceBoard(ctx, db.PlaceBoardParams{BoardID: board, PersonID: person, Place: int64(place)})
}

func (d *DB) RemoveBoardPerson(ctx context.Context, board, person core.ID) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		if err := d.q(ctx).ForgetUnseen(ctx, db.ForgetUnseenParams{PersonID: person, BoardID: board}); err != nil {
			return err
		}
		return d.q(ctx).RemoveBoardPerson(ctx, db.RemoveBoardPersonParams{BoardID: board, PersonID: person})
	})
}

func (d *DB) RenameEverywhere(ctx context.Context, owner, person core.ID, name string, lines []boards.Line) error {
	return d.InTx(ctx, func(ctx context.Context) error {
		q := d.q(ctx)
		if err := q.RenameAuthor(ctx, db.RenameAuthorParams{AuthorPerson: &person, AuthorName: name}); err != nil {
			return err
		}
		if err := q.RenameInHistory(ctx, db.RenameInHistoryParams{ActorPerson: &person, ActorName: name}); err != nil {
			return err
		}
		for _, l := range lines {
			if err := q.RenameInTexts(ctx, db.RenameInTextsParams{OwnerID: owner, Head: l.Head, Tail: l.Tail, Now: l.Now}); err != nil {
				return err
			}
		}
		// Also in the events of the last days, a few at a time because some can be large.
		for seq, more := int64(0), true; more; {
			rows, err := q.EventsSince(ctx, db.EventsSinceParams{OwnerID: owner, Seq: seq, Limit: 500, Size: 1 << 20})
			if err != nil {
				return err
			}
			more = len(rows) > 0
			for _, p := range rows {
				var now []byte
				if now, seq, err = boards.RenameEvent([]byte(p), person, name, lines); err != nil {
					return err
				}
				if now == nil {
					continue
				}
				if err := q.UpdateEvent(ctx, db.UpdateEventParams{Payload: string(now), OwnerID: owner, Seq: seq}); err != nil {
					return err
				}
			}
		}
		return nil
	})
}

func (d *DB) PersonRef(ctx context.Context, owner, id core.ID) (core.PersonRef, error) {
	r, err := d.q(ctx).PersonOf(ctx, db.PersonOfParams{ID: id, OwnerID: owner})
	return personRef(r), translate(err, "person")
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

func (d *DB) BoardLeftovers(ctx context.Context, owner, id core.ID) (bool, error) {
	return d.q(ctx).BoardLeftovers(ctx, db.BoardLeftoversParams{OwnerID: owner, Board: string(id)})
}

func (d *DB) CardLeftovers(ctx context.Context, id core.ID) (bool, error) {
	return d.q(ctx).CardLeftovers(ctx, id)
}

func (d *DB) InsertBoard(ctx context.Context, owner core.ID, b boards.Board) error {
	return translate(d.q(ctx).InsertBoard(ctx, db.InsertBoardParams{ID: b.ID, OwnerID: owner, Code: b.Code, Name: b.Name, Color: b.Color, CreatedAt: b.CreatedAt}), "board")
}

func (d *DB) UpdateBoard(ctx context.Context, b boards.Board) error {
	return d.q(ctx).UpdateBoard(ctx, db.UpdateBoardParams{ID: b.ID, Code: b.Code, Name: b.Name, Color: b.Color, ArchivedAt: b.ArchivedAt})
}

func (d *DB) DeleteBoard(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteBoard(ctx, id) }

func list(r db.List) boards.List {
	return boards.List{ID: r.ID, BoardID: r.BoardID, Name: r.Name, Color: r.Color, CardLimit: int(r.CardLimit), ShowLast: int(r.ShowLast), ShowDays: r.ShowDays, Done: r.Done, Collapsed: r.Collapsed, Position: r.Position, ArchivedAt: r.ArchivedAt}
}

func (d *DB) Lists(ctx context.Context, board core.ID) ([]boards.List, error) {
	rows, err := d.q(ctx).Lists(ctx, board)
	return each(rows, err, list)
}

func (d *DB) AllLists(ctx context.Context, board core.ID) ([]boards.List, error) {
	rows, err := d.q(ctx).AllLists(ctx, board)
	return each(rows, err, list)
}

func (d *DB) List(ctx context.Context, person, id core.ID) (boards.List, error) {
	r, err := d.q(ctx).List(ctx, db.ListParams{PersonID: person, ID: id})
	return list(r), translate(err, "list")
}

func (d *DB) InsertList(ctx context.Context, l boards.List) error {
	return translate(d.q(ctx).InsertList(ctx, db.InsertListParams{ID: l.ID, BoardID: l.BoardID, Name: l.Name, Color: l.Color, CardLimit: int64(l.CardLimit), ShowLast: int64(l.ShowLast), ShowDays: l.ShowDays, Done: l.Done, Collapsed: l.Collapsed, Position: l.Position}), "list")
}

func (d *DB) UpdateList(ctx context.Context, l boards.List) error {
	return d.q(ctx).UpdateList(ctx, db.UpdateListParams{ID: l.ID, Name: l.Name, Color: l.Color, CardLimit: int64(l.CardLimit), ShowLast: int64(l.ShowLast), ShowDays: l.ShowDays, Done: l.Done, Collapsed: l.Collapsed, Position: l.Position, ArchivedAt: l.ArchivedAt})
}

func (d *DB) CardsIn(ctx context.Context, list core.ID) ([]core.ID, error) {
	return d.q(ctx).CardsIn(ctx, list)
}

func (d *DB) DeleteList(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteList(ctx, id) }

// assignee is who has a card, or nil.
func assignee(agent *core.ID, agentName, agentColor, agentIcon *string, person *core.ID, name, color, picture *string) *core.ActorRef {
	var a core.ActorRef
	switch {
	case agent != nil:
		a = core.ActorRef{Name: *agentName, Automated: true, AgentID: agent, Color: *agentColor, Icon: *agentIcon}
	case person == nil:
		return nil
	}
	a = a.Resolve(person, name, color, picture)
	return &a
}

// assigned is what a card keeps of it: the person, or the agent or script.
func assigned(a *core.ActorRef) (person, agent *core.ID) {
	switch {
	case a == nil:
		return nil, nil
	case a.Automated:
		return nil, a.AgentID
	}
	return &a.PersonID, nil
}

func card(r db.CardRow) boards.Card {
	return boards.Card{ID: r.ID, Code: r.Code, BoardID: r.BoardID, ListID: r.ListID, Title: r.Title, Position: r.Position, HasDescription: r.HasDescription,
		ItemsDone: int(r.ItemsDone), ItemsTotal: int(r.ItemsTotal), Comments: int(r.CommentCount), Attachments: int(r.AttachmentCount),
		CreatedAt: r.CreatedAt, InListSince: r.InListSince, AssignedAt: r.AssignedAt, ArchivedAt: r.ArchivedAt,
		Assignee: assignee(r.AssigneeAgent, r.AgentName, r.AgentColor, r.AgentIcon, r.AssigneePerson, r.PersonName, r.PersonColor, r.PersonPicture)}
}

func (d *DB) Cards(ctx context.Context, board core.ID) ([]boards.Card, error) {
	rows, err := d.q(ctx).Cards(ctx, board)
	return each(rows, err, func(r db.CardsRow) boards.Card { return card(db.CardRow(r)) })
}

func (d *DB) LatestCards(ctx context.Context, list core.ID, q boards.Latest) ([]boards.Card, error) {
	rows, err := d.q(ctx).LatestCards(ctx, db.LatestCardsParams{List: list, After: q.After, At: q.From, ID: q.ID, Max: int64(q.Limit)})
	return each(rows, err, func(r db.LatestCardsRow) boards.Card { return card(db.CardRow(r)) })
}

func (d *DB) CountCards(ctx context.Context, list core.ID, from boards.Latest) (int, error) {
	n, err := d.q(ctx).CountCards(ctx, db.CountCardsParams{List: list, At: from.From, ID: from.ID})
	return int(n), err
}

func (d *DB) Card(ctx context.Context, person, id core.ID) (boards.Card, error) {
	r, err := d.q(ctx).Card(ctx, db.CardParams{PersonID: person, ID: id})
	return card(r), translate(err, "card")
}

func (d *DB) InsertCard(ctx context.Context, c boards.Card, description string) (code string, err error) {
	person, agent := assigned(c.Assignee)
	err = d.InTx(ctx, func(ctx context.Context) error {
		n, err := d.q(ctx).NextCardNumber(ctx, c.BoardID)
		if err != nil {
			return err
		}
		code = fmt.Sprintf("%s-%d", n.Code, n.LastCard)
		return d.q(ctx).InsertCard(ctx, db.InsertCardParams{ID: c.ID, BoardID: c.BoardID, ListID: c.ListID, Title: c.Title, Description: description, Position: c.Position, CreatedAt: c.CreatedAt, InListSince: c.InListSince, AssignedAt: c.AssignedAt, Number: n.LastCard, AssigneePerson: person, AssigneeAgent: agent})
	})
	return code, translate(err, "card")
}

func (d *DB) CardByCode(ctx context.Context, owner core.ID, board string, number int) (core.ID, error) {
	id, err := d.q(ctx).CardByCode(ctx, db.CardByCodeParams{OwnerID: owner, Code: board, Number: int64(number)})
	return id, translate(err, "card")
}

func (d *DB) UpdateCard(ctx context.Context, c boards.Card) error {
	person, agent := assigned(c.Assignee)
	return d.q(ctx).UpdateCard(ctx, db.UpdateCardParams{ID: c.ID, ListID: c.ListID, Title: c.Title, Position: c.Position,
		ItemsDone: int64(c.ItemsDone), ItemsTotal: int64(c.ItemsTotal), CommentCount: int64(c.Comments), AttachmentCount: int64(c.Attachments), InListSince: c.InListSince, AssignedAt: c.AssignedAt, ArchivedAt: c.ArchivedAt, AssigneePerson: person, AssigneeAgent: agent})
}

func (d *DB) AssignedCards(ctx context.Context, board core.ID, a core.ActorRef) ([]core.ID, error) {
	person, agent := assigned(&a)
	return d.q(ctx).AssignedCards(ctx, db.AssignedCardsParams{Board: board, Person: person, Agent: agent})
}

func (d *DB) AgentRefs(ctx context.Context, person core.ID) ([]core.ActorRef, error) {
	p, err := d.Person(ctx, person)
	if err != nil {
		return nil, err
	}
	rows, err := d.q(ctx).Agents(ctx, person)
	return each(rows, err, func(r db.Agent) core.ActorRef {
		return core.Actor{PersonID: p.ID, Person: p.Name, AgentID: r.ID, Name: r.Name, Color: r.Color, Icon: r.Icon}.Ref()
	})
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

func (d *DB) FindCards(ctx context.Context, person core.ID, board *core.ID, words []string, limit int) ([]boards.FoundCard, error) {
	all, err := json.Marshal(words)
	if err != nil {
		return nil, err
	}
	rows, err := d.q(ctx).FindCards(ctx, db.FindCardsParams{PersonID: person, Board: board, Words: string(all), Max: int64(limit)})
	return each(rows, err, func(r db.FindCardsRow) boards.FoundCard {
		c := boards.Card{ID: r.ID, Code: r.Code, BoardID: r.BoardID, ListID: r.ListID, Title: r.Title, Position: r.Position, HasDescription: r.HasDescription,
			ItemsDone: int(r.ItemsDone), ItemsTotal: int(r.ItemsTotal), Comments: int(r.CommentCount), Attachments: int(r.AttachmentCount), CreatedAt: r.CreatedAt, InListSince: r.InListSince, AssignedAt: r.AssignedAt,
			Assignee: assignee(r.AssigneeAgent, r.AgentName, r.AgentColor, r.AgentIcon, r.AssigneePerson, r.PersonName, r.PersonColor, r.PersonPicture)}
		return boards.FoundCard{Card: c, ListName: r.ListName, BoardName: r.BoardName}
	})
}

func (d *DB) Assigned(ctx context.Context, viewer core.ID, a core.ActorRef, list *core.ID, limit int) ([]boards.AssignedCard, error) {
	person, agent := assigned(&a)
	rows, err := d.q(ctx).Assigned(ctx, db.AssignedParams{Viewer: viewer, Person: person, Agent: agent, List: list, Max: int64(limit)})
	return each(rows, err, func(r db.AssignedRow) boards.AssignedCard {
		c := boards.AssignedCard{ListName: r.ListName, ListColor: r.ListColor, BoardName: r.BoardName, Card: boards.Card{ID: r.ID, Code: r.Code, BoardID: r.BoardID, ListID: r.ListID, Title: r.Title, Position: r.Position, HasDescription: r.HasDescription,
			ItemsDone: int(r.ItemsDone), ItemsTotal: int(r.ItemsTotal), Comments: int(r.CommentCount), Attachments: int(r.AttachmentCount), CreatedAt: r.CreatedAt, InListSince: r.InListSince, AssignedAt: r.AssignedAt,
			Assignee: assignee(r.AssigneeAgent, r.AgentName, r.AgentColor, r.AgentIcon, r.AssigneePerson, r.PersonName, r.PersonColor, r.PersonPicture)}}
		if r.CommentID != nil {
			author := core.ActorRef{Name: *r.AuthorName, Automated: *r.AuthorAutomated, AgentID: r.AuthorAgent, Color: *r.AuthorColor, Icon: *r.AuthorIcon}
			c.LastComment = &boards.Comment{ID: *r.CommentID, CardID: r.ID, Author: author.Resolve(r.AuthorPerson, r.AuthorPersonName, r.AuthorPersonColor, r.AuthorPersonPicture), Text: r.CommentText, CreatedAt: *r.CommentAt, EditedAt: r.CommentEditedAt}
		}
		return c
	})
}

func (d *DB) AssignedDone(ctx context.Context, viewer core.ID, a core.ActorRef) ([]boards.DoneCards, error) {
	person, agent := assigned(&a)
	rows, err := d.q(ctx).AssignedDone(ctx, db.AssignedDoneParams{Viewer: viewer, Person: person, Agent: agent})
	return each(rows, err, func(r db.AssignedDoneRow) boards.DoneCards {
		return boards.DoneCards{BoardID: r.BoardID, BoardName: r.BoardName, ListID: r.ID, ListName: r.Name, ListColor: r.Color, Count: int(r.Cards)}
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
	return each(rows, err, func(r db.ListCommentsRow) boards.Comment { return comment(db.CommentsRow(r)) })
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

func (d *DB) Checklist(ctx context.Context, person, id core.ID) (boards.Checklist, error) {
	r, err := d.q(ctx).Checklist(ctx, db.ChecklistParams{PersonID: person, ID: id})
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

func (d *DB) Item(ctx context.Context, person, id core.ID) (boards.Item, error) {
	r, err := d.q(ctx).Item(ctx, db.ItemParams{PersonID: person, ID: id})
	return boards.Item(r), translate(err, "checklist item")
}

func (d *DB) InsertItem(ctx context.Context, i boards.Item) error {
	return translate(d.q(ctx).InsertItem(ctx, db.InsertItemParams(i)), "checklist item")
}

func (d *DB) UpdateItem(ctx context.Context, i boards.Item) error {
	return d.q(ctx).UpdateItem(ctx, db.UpdateItemParams{ID: i.ID, Text: i.Text, Done: i.Done})
}

func (d *DB) DeleteItem(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteItem(ctx, id) }

func (d *DB) Links(ctx context.Context, card core.ID) ([]boards.Link, error) {
	rows, err := d.q(ctx).Links(ctx, card)
	return each(rows, err, func(r db.Link) boards.Link { return boards.Link(r) })
}

func (d *DB) Link(ctx context.Context, person, id core.ID) (boards.Link, error) {
	r, err := d.q(ctx).Link(ctx, db.LinkParams{PersonID: person, ID: id})
	return boards.Link(r), translate(err, "link")
}

func (d *DB) InsertLink(ctx context.Context, l boards.Link) error {
	return translate(d.q(ctx).InsertLink(ctx, db.InsertLinkParams(l)), "link")
}

func (d *DB) DeleteLink(ctx context.Context, id core.ID) error { return d.q(ctx).DeleteLink(ctx, id) }

func comment(r db.CommentsRow) boards.Comment {
	c := r.Comment
	author := core.ActorRef{Name: c.AuthorName, Automated: c.AuthorAutomated, AgentID: c.AuthorAgent, Color: c.AuthorColor, Icon: c.AuthorIcon}
	return boards.Comment{ID: c.ID, CardID: c.CardID, Author: author.Resolve(c.AuthorPerson, r.PersonName, r.PersonColor, r.PersonPicture), Text: c.Text, CreatedAt: c.CreatedAt, EditedAt: c.EditedAt}
}

func (d *DB) Comments(ctx context.Context, card core.ID) ([]boards.Comment, error) {
	rows, err := d.q(ctx).Comments(ctx, card)
	return each(rows, err, comment)
}

func (d *DB) Comment(ctx context.Context, person, id core.ID) (boards.Comment, error) {
	r, err := d.q(ctx).Comment(ctx, db.CommentParams{PersonID: person, ID: id})
	return comment(db.CommentsRow(r)), translate(err, "comment")
}

func (d *DB) InsertComment(ctx context.Context, c boards.Comment) error {
	return translate(d.q(ctx).InsertComment(ctx, db.InsertCommentParams{ID: c.ID, CardID: c.CardID, AuthorName: c.Author.Name, AuthorAutomated: c.Author.Automated, AuthorPerson: &c.Author.PersonID, AuthorAgent: c.Author.AgentID, AuthorColor: c.Author.Color, AuthorIcon: c.Author.Icon, Text: c.Text, CreatedAt: c.CreatedAt}), "comment")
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
		return boards.HistoryEntry{ID: r.ID, CardID: r.CardID, Actor: core.ActorRef{Name: r.ActorName, Automated: r.ActorAutomated}.Resolve(r.ActorPerson, r.PersonName, r.PersonColor, r.PersonPicture), Text: r.Text, At: r.At, HasPrevious: r.HasPrevious}
	})
}

func (d *DB) InsertHistory(ctx context.Context, h boards.HistoryEntry, previous *string) error {
	return d.q(ctx).InsertHistory(ctx, db.InsertHistoryParams{ID: h.ID, CardID: h.CardID, ActorName: h.Actor.Name, ActorAutomated: h.Actor.Automated, ActorPerson: &h.Actor.PersonID, Text: h.Text, At: h.At, PreviousDescription: previous})
}

func (d *DB) ForgetDescriptions(ctx context.Context, card core.ID, keep int) error {
	return d.q(ctx).ForgetDescriptions(ctx, db.ForgetDescriptionsParams{CardID: card, Keep: int64(keep)})
}

func (d *DB) PreviousDescription(ctx context.Context, person, entry core.ID) (core.ID, string, error) {
	r, err := d.q(ctx).PreviousDescription(ctx, db.PreviousDescriptionParams{PersonID: person, ID: entry})
	if err != nil {
		return "", "", translate(err, "earlier description")
	}
	return r.CardID, *r.PreviousDescription, nil
}

func (d *DB) Archived(ctx context.Context, person core.ID, kind string, before time.Time, limit int) ([]boards.ArchivedItem, error) {
	rows, err := d.q(ctx).Archived(ctx, db.ArchivedParams{PersonID: person, OnlyKind: kind, Before: &before, Max: int64(limit)})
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
