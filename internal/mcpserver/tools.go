package mcpserver

import (
	"context"
	"fmt"
	"time"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// What tools answer with. Shorter than the API's answers, and nested, because
// agents read it all.
type (
	board struct {
		ID       core.ID  `json:"id"`
		Code     string   `json:"code" jsonschema:"works wherever the ID does"`
		Name     string   `json:"name"`
		Color    string   `json:"color"`
		URL      string   `json:"url" jsonschema:"its page. Give people this link as it is"`
		Lists    int      `json:"lists"`
		Cards    int      `json:"cards"`
		Archived bool     `json:"archived,omitempty"`
		ReadOnly bool     `json:"readOnly,omitempty" jsonschema:"you can only look at this one"`
		People   []string `json:"people,omitempty" jsonschema:"everyone on it, when it is shared"`
	}
	allBoards struct {
		Person string  `json:"person" jsonschema:"who connected you. Assign a card to them by this name when it waits for them"`
		Boards []board `json:"boards"`
	}
	wholeBoard struct {
		ID       core.ID  `json:"id"`
		Code     string   `json:"code" jsonschema:"works wherever the ID does"`
		Name     string   `json:"name"`
		Color    string   `json:"color"`
		URL      string   `json:"url" jsonschema:"its page. Give people this link as it is"`
		Archived bool     `json:"archived,omitempty"`
		ReadOnly bool     `json:"readOnly,omitempty" jsonschema:"you can only look at this one"`
		Person   string   `json:"person,omitempty" jsonschema:"who connected you. Assign a card to them by this name when it waits for them"`
		People   []string `json:"people,omitempty" jsonschema:"everyone on it, when it is shared"`
		Lists    []list   `json:"lists" jsonschema:"in the order shown, from left to right"`
	}
	list struct {
		ID        core.ID `json:"id"`
		Name      string  `json:"name"`
		Color     string  `json:"color,omitempty"`
		CardLimit int     `json:"cardLimit,omitempty"`
		ShowLast  int     `json:"showLast,omitempty" jsonschema:"only this many cards show, the last that came in, or those of this many days with showDays"`
		ShowDays  bool    `json:"showDays,omitempty"`
		Done      bool    `json:"done,omitempty" jsonschema:"the cards in it are done"`
		Collapsed bool    `json:"collapsed,omitempty"`
		Cards     []front `json:"cards,omitempty" jsonschema:"in the order shown, from top to bottom"`
		Older     int     `json:"olderCards,omitempty" jsonschema:"how many older cards are left out here. Ask for this list in lists to get them too"`
	}
	front struct {
		Code           string    `json:"code" jsonschema:"works as its ID"`
		Title          string    `json:"title"`
		HasDescription bool      `json:"hasDescription,omitempty"`
		Assignee       string    `json:"assignee,omitempty"`
		Checklist      string    `json:"checklist,omitempty" jsonschema:"ticked items of all items, such as 2/5"`
		Comments       int       `json:"comments,omitempty"`
		Attachments    int       `json:"attachments,omitempty"`
		Description    string    `json:"description,omitempty"`
		CommentTexts   []comment `json:"commentTexts,omitempty" jsonschema:"oldest first"`
	}
	foundCards struct {
		Cards []foundCard `json:"cards"`
		More  bool        `json:"more,omitempty" jsonschema:"there are others, use more words"`
	}
	foundCard struct {
		Code     string `json:"code"`
		Title    string `json:"title"`
		URL      string `json:"url" jsonschema:"its page. Give people this link as it is"`
		List     string `json:"list"`
		Board    string `json:"board"`
		Assignee string `json:"assignee,omitempty"`
	}
	assignedCards struct {
		Cards []assignedCard `json:"cards" jsonschema:"what was assigned or commented on last comes first"`
		Done  []doneCards    `json:"done,omitempty" jsonschema:"how many more are in lists for cards that are done"`
		More  bool           `json:"more,omitempty" jsonschema:"there are others, older than these"`
	}
	assignedCard struct {
		Code    string    `json:"code"`
		Title   string    `json:"title"`
		URL     string    `json:"url" jsonschema:"its page. Give people this link as it is"`
		List    string    `json:"list"`
		Board   string    `json:"board"`
		Since   time.Time `json:"assignedAt"`
		Comment *said     `json:"lastComment,omitempty" jsonschema:"the start of the last comment, unless whoever has the card wrote it"`
	}
	said struct {
		Author string    `json:"author"`
		Text   string    `json:"text"`
		At     time.Time `json:"at"`
	}
	doneCards struct {
		Board string `json:"board"`
		List  string `json:"list"`
		Count int    `json:"count"`
	}
	changedBoard struct {
		Code string `json:"code"`
		URL  string `json:"url" jsonschema:"its page. Give people this link as it is"`
	}
	changedCards struct {
		Cards []changedCard `json:"cards"`
	}
	changedCard struct {
		Code       string    `json:"code"`
		Title      string    `json:"title"`
		List       string    `json:"list"`
		CommentIDs []core.ID `json:"commentIds,omitempty"`
	}
	card struct {
		ID          core.ID     `json:"id"`
		Code        string      `json:"code" jsonschema:"works wherever the ID does"`
		BoardID     core.ID     `json:"boardId"`
		ListID      core.ID     `json:"listId"`
		List        string      `json:"list" jsonschema:"name of its list"`
		Title       string      `json:"title"`
		URL         string      `json:"url" jsonschema:"its page. Give people this link as it is"`
		Archived    bool        `json:"archived,omitempty"`
		Assignee    string      `json:"assignee,omitempty"`
		Description string      `json:"description,omitempty" jsonschema:"Markdown"`
		Checklists  []checklist `json:"checklists,omitempty"`
		Links       []link      `json:"links,omitempty" jsonschema:"to discussions, pull requests, and other pages, newest first"`
		Comments    []comment   `json:"comments,omitempty" jsonschema:"oldest first"`
		Attachments []file      `json:"attachments,omitempty" jsonschema:"get_attachment shows what is in them"`
	}
	checklist struct {
		ID    core.ID `json:"id"`
		Name  string  `json:"name"`
		Items []item  `json:"items,omitempty"`
	}
	item struct {
		ID   core.ID `json:"id"`
		Text string  `json:"text"`
		Done bool    `json:"done"`
	}
	link struct {
		ID   core.ID `json:"id"`
		URL  string  `json:"url"`
		Name string  `json:"name"`
	}
	comment struct {
		ID     core.ID   `json:"id"`
		Author string    `json:"author"`
		Text   string    `json:"text" jsonschema:"Markdown"`
		At     time.Time `json:"at"`
	}
	// Without the text, which the agent just wrote.
	written struct {
		ID     core.ID   `json:"id"`
		Author string    `json:"author"`
		At     time.Time `json:"at"`
	}
	file struct {
		ID   core.ID `json:"id"`
		Name string  `json:"name"`
		Type string  `json:"type"`
		Size int64   `json:"size" jsonschema:"in bytes"`
	}
	past struct {
		ID      core.ID   `json:"id"`
		Who     string    `json:"who"`
		What    string    `json:"what"`
		At      time.Time `json:"at"`
		Earlier bool      `json:"hasEarlierDescription,omitempty" jsonschema:"get_earlier_description shows the description from before this change"`
	}
	history struct {
		History []past `json:"history"`
	}
	placedCard struct {
		ID      core.ID `json:"id"`
		Code    string  `json:"code" jsonschema:"works wherever the ID does"`
		BoardID core.ID `json:"boardId"`
		ListID  core.ID `json:"listId"`
		Title   string  `json:"title"`
		URL     string  `json:"url" jsonschema:"its page. Give people this link as it is"`
	}
	text struct {
		Text string `json:"text"`
	}
	done struct {
		OK bool `json:"ok"`
	}
	archive struct {
		Items []archived `json:"items" jsonschema:"latest first, at most 50"`
	}
	archived struct {
		Type       string    `json:"type"`
		ID         core.ID   `json:"id"`
		Code       string    `json:"code,omitempty"`
		Name       string    `json:"name"`
		Board      string    `json:"board"`
		List       string    `json:"list,omitempty"`
		ArchivedAt time.Time `json:"archivedAt"`
	}
)

// page is the link to a board or card.
func (s *Server) page(code string) string { return s.url + "/b/" + code }

func (s *Server) board(b boards.Board) wholeBoard {
	return wholeBoard{ID: b.ID, Code: b.Code, Name: b.Name, Color: b.Color, URL: s.page(b.Code), Archived: b.ArchivedAt != nil, Lists: []list{}}
}

// person is the name of whoever connected the agent that asks.
func person(ctx context.Context) string {
	a, _ := core.ActorFrom(ctx)
	return a.Person
}

// people names everyone on a board that more than one person can see.
func people(all []boards.Member) (names []string) {
	if len(all) > 1 {
		for _, p := range all {
			names = append(names, p.Name)
		}
	}
	return names
}

func toList(l boards.List) list {
	return list{ID: l.ID, Name: l.Name, Color: l.Color, CardLimit: l.CardLimit, ShowLast: l.ShowLast, ShowDays: l.ShowDays, Done: l.Done, Collapsed: l.Collapsed}
}

func (s *Server) placed(c boards.Card) placedCard {
	return placedCard{ID: c.ID, Code: c.Code, BoardID: c.BoardID, ListID: c.ListID, Title: c.Title, URL: s.page(c.Code)}
}

// name says who did something, to the agent that asks.
func name(ctx context.Context, r core.ActorRef) string {
	a, _ := core.ActorFrom(ctx)
	return r.To(a.PersonID)
}

// assignee is empty when nobody has the card.
func assignee(ctx context.Context, c boards.Card) string {
	if c.Assignee == nil {
		return ""
	}
	return name(ctx, *c.Assignee)
}

func toComment(ctx context.Context, m boards.Comment) comment {
	return comment{ID: m.ID, Author: name(ctx, m.Author), Text: m.Text, At: m.CreatedAt}
}

func toWritten(ctx context.Context, m boards.Comment) written {
	return written{ID: m.ID, Author: name(ctx, m.Author), At: m.CreatedAt}
}

func pasts(ctx context.Context, all []boards.HistoryEntry) []past {
	out := []past{}
	for _, h := range all {
		out = append(out, past{ID: h.ID, Who: name(ctx, h.Actor), What: h.Text, At: h.At, Earlier: h.HasPrevious})
	}
	return out
}

// place says where something goes. Shared by the tools that need it.
type place struct {
	After *core.ID `json:"after,omitempty" jsonschema:"ID of the one it goes right after, or its code for a card"`
	First bool     `json:"first,omitempty" jsonschema:"put it first. Not together with after. Without either it goes last"`
}

func (p place) to() boards.Placement { return boards.Placement{After: p.After, First: p.First} }

func (s *Server) tools(srv *toolbox) {
	type (
		none   struct{}
		cardID struct {
			CardID core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
		}
	)
	ok := func(err error) (done, error) { return done{err == nil}, err }

	// Reading
	add(srv, reads, "list_boards", "List boards", "Lists all boards that are not archived.",
		func(ctx context.Context, _ none) (allBoards, error) {
			all, err := s.boards.Boards(ctx)
			out := allBoards{Person: person(ctx), Boards: []board{}}
			for _, b := range all {
				n := 0
				for _, c := range b.CardsPerList {
					n += c
				}
				out.Boards = append(out.Boards, board{ID: b.ID, Code: b.Code, Name: b.Name, Color: b.Color, URL: s.page(b.Code), Lists: len(b.CardsPerList), Cards: n, ReadOnly: b.Role == core.Read, People: people(b.People)})
			}
			return out, err
		})
	add(srv, reads, "get_board", "Get a board", "Shows a board, or only some of its lists, with the cards in them. A list can leave out its older cards, unless you ask for it in lists. get_card shows everything on one card.",
		func(ctx context.Context, in struct {
			BoardID      core.ID  `json:"boardId" jsonschema:"ID or code, such as HOME"`
			Lists        []string `json:"lists,omitempty" jsonschema:"only these lists, by ID or name"`
			Descriptions bool     `json:"descriptions,omitempty" jsonschema:"also the cards' descriptions"`
			Comments     bool     `json:"comments,omitempty" jsonschema:"also the texts of the comments"`
		}) (wholeBoard, error) {
			v, err := s.boards.BoardPart(ctx, in.BoardID, boards.Part{Lists: in.Lists, Descriptions: in.Descriptions, Comments: in.Comments, Recent: true})
			if err != nil {
				return wholeBoard{}, err
			}
			out, at := s.board(v.Board), map[core.ID]int{}
			out.ReadOnly, out.Person, out.People = v.Role == core.Read, person(ctx), people(v.People)
			for i, l := range v.Lists {
				at[l.ID] = i
				out.Lists = append(out.Lists, toList(l))
			}
			texts, said := map[core.ID]string{}, map[core.ID][]comment{}
			for _, d := range v.Descriptions {
				texts[d.CardID] = d.Text
			}
			for _, m := range v.Comments {
				said[m.CardID] = append(said[m.CardID], toComment(ctx, m))
			}
			for _, o := range v.Older {
				out.Lists[at[o.ListID]].Older = o.Count
			}
			for _, c := range v.Cards {
				f := front{Code: c.Code, Title: c.Title, Assignee: assignee(ctx, c), Description: texts[c.ID], CommentTexts: said[c.ID], Attachments: c.Attachments}
				// No need to say that there is something, next to the thing itself.
				f.HasDescription = c.HasDescription && f.Description == ""
				if len(f.CommentTexts) == 0 {
					f.Comments = c.Comments
				}
				if c.ItemsTotal > 0 {
					f.Checklist = progress(c)
				}
				l := &out.Lists[at[c.ListID]]
				l.Cards = append(l.Cards, f)
			}
			return out, nil
		})
	add(srv, reads, "find_cards", "Find cards", "Finds cards by words in their title, description, comments or checklists. At most 25, not from the archive.",
		func(ctx context.Context, in struct {
			Text    string  `json:"text" jsonschema:"the card has all these words, or words that contain them"`
			BoardID core.ID `json:"boardId,omitempty" jsonschema:"only on this board, by ID or code"`
		}) (foundCards, error) {
			f, err := s.boards.FindCards(ctx, in.BoardID, in.Text)
			out := foundCards{Cards: []foundCard{}, More: f.More}
			for _, c := range f.Cards {
				out.Cards = append(out.Cards, foundCard{c.Code, c.Title, s.page(c.Code), c.ListName, c.BoardName, assignee(ctx, c.Card)})
			}
			return out, err
		})
	add(srv, reads, "assigned_cards", "Get assigned cards", "Lists the cards that are assigned to you, from all boards, or with person those assigned to whoever connected you. Cards in lists that mean done are only counted.",
		func(ctx context.Context, in struct {
			Person bool `json:"person,omitempty" jsonschema:"what is assigned to the person who connected you, instead of to you"`
		}) (assignedCards, error) {
			all, err := s.boards.Assigned(ctx, in.Person, "")
			out := assignedCards{Cards: []assignedCard{}, More: all.More}
			for _, c := range all.Cards {
				a := assignedCard{Code: c.Code, Title: c.Title, URL: s.page(c.Code), List: c.ListName, Board: c.BoardName, Since: *c.AssignedAt}
				if m := c.LastComment; m != nil {
					a.Comment = &said{name(ctx, m.Author), m.Text, m.CreatedAt}
				}
				out.Cards = append(out.Cards, a)
			}
			for _, d := range all.Done {
				out.Done = append(out.Done, doneCards{d.BoardName, d.ListName, d.Count})
			}
			return out, err
		})
	add(srv, reads, "get_card", "Get a card", "Shows everything on a card: description, links, checklists, comments and attachments. get_card_history has who changed it.",
		func(ctx context.Context, in cardID) (card, error) {
			v, err := s.boards.Card(ctx, in.CardID)
			if err != nil {
				return card{}, err
			}
			c := v.Card
			out := card{ID: c.ID, Code: c.Code, BoardID: c.BoardID, ListID: c.ListID, List: v.ListName, Title: c.Title, URL: s.page(c.Code), Archived: c.ArchivedAt != nil,
				Assignee: assignee(ctx, c), Description: v.Description}
			for _, k := range v.Checklists {
				ck := checklist{ID: k.ID, Name: k.Name}
				for _, i := range v.Items {
					if i.ChecklistID == k.ID {
						ck.Items = append(ck.Items, item{ID: i.ID, Text: i.Text, Done: i.Done})
					}
				}
				out.Checklists = append(out.Checklists, ck)
			}
			for _, l := range v.Links {
				out.Links = append(out.Links, link{l.ID, l.URL, l.Name})
			}
			for _, m := range v.Comments {
				out.Comments = append(out.Comments, toComment(ctx, m))
			}
			files, err := s.files.OnCard(ctx, c.ID)
			for _, f := range files {
				out.Attachments = append(out.Attachments, toFile(f))
			}
			return out, err
		})
	add(srv, reads, "get_card_history", "Get a card's history", "Shows who changed a card and when, newest first, 50 at a time.",
		func(ctx context.Context, in struct {
			CardID core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			Before core.ID `json:"before,omitempty" jsonschema:"only entries older than the one with this ID"`
		}) (history, error) {
			all, err := s.boards.History(ctx, in.CardID, in.Before)
			return history{pasts(ctx, all)}, err
		})
	type entryID struct {
		HistoryID core.ID `json:"historyId" jsonschema:"ID of a history entry that has an earlier description"`
	}
	add(srv, reads, "get_earlier_description", "Get an earlier description", "Shows a card's description from before the change in a history entry.",
		func(ctx context.Context, in entryID) (text, error) {
			d, err := s.boards.PreviousDescription(ctx, in.HistoryID)
			return text{d.Text}, err
		})
	add(srv, reads, "list_archive", "List the archive", "Lists archived cards, lists and boards of all boards, latest first.",
		func(ctx context.Context, in struct {
			Type   string    `json:"type,omitempty" jsonschema:"only this type: card, list or board"`
			Before time.Time `json:"before,omitzero" jsonschema:"only what was archived before this time"`
		}) (archive, error) {
			all, err := s.boards.Archived(ctx, in.Type, in.Before, 50)
			out := archive{Items: []archived{}}
			for _, a := range all {
				out.Items = append(out.Items, archived{a.Type, a.ID, a.Code, a.Name, a.BoardName, a.ListName, a.ArchivedAt})
			}
			return out, err
		})

	// Boards and lists
	add(srv, changes, "create_board", "Create a board", "Creates a board. It starts with the lists To do, Doing and Done, unless you name others.",
		func(ctx context.Context, in struct {
			Name  string   `json:"name"`
			Code  string   `json:"code,omitempty" jsonschema:"2 to 10 letters and digits, starting with a letter. Its cards are then HOME-1, HOME-2 and so on. Made from the name when left out"`
			Color string   `json:"color,omitempty" jsonschema:"blue, plum, forest, coral, yellow, teal, lime, or rose"`
			Lists []string `json:"lists,omitempty" jsonschema:"names of its lists"`
		}) (wholeBoard, error) {
			b, err := s.boards.CreateBoard(ctx, boards.NewBoard{Name: in.Name, Code: in.Code, Color: in.Color, Lists: in.Lists})
			if err != nil {
				return wholeBoard{}, err
			}
			v, err := s.boards.Board(ctx, b.ID)
			out := s.board(b)
			for _, l := range v.Lists {
				out.Lists = append(out.Lists, toList(l))
			}
			return out, err
		})
	add(srv, repeats, "update_board", "Change a board", "Changes a board's name, color or code. Links with the old code keep working.",
		func(ctx context.Context, in struct {
			BoardID core.ID `json:"boardId" jsonschema:"ID or code, such as HOME"`
			Name    *string `json:"name,omitempty"`
			Code    *string `json:"code,omitempty" jsonschema:"2 to 10 letters and digits, starting with a letter"`
			Color   *string `json:"color,omitempty" jsonschema:"blue, plum, forest, coral, yellow, teal, lime, or rose"`
		}) (changedBoard, error) {
			b, err := s.boards.UpdateBoard(ctx, in.BoardID, boards.BoardPatch{Name: in.Name, Code: in.Code, Color: in.Color})
			return changedBoard{b.Code, s.page(b.Code)}, err
		})
	add(srv, changes, "create_list", "Add a list", "Adds a list to a board.",
		func(ctx context.Context, in struct {
			place
			BoardID   core.ID `json:"boardId" jsonschema:"ID or code, such as HOME"`
			Name      string  `json:"name"`
			Color     string  `json:"color,omitempty" jsonschema:"none, sky, lime, amber, rose or lilac"`
			CardLimit int     `json:"cardLimit,omitempty" jsonschema:"the list is highlighted when it has more cards than this"`
			ShowLast  int     `json:"showLast,omitempty" jsonschema:"show only the last cards, for a list such as Done. The older ones are hidden, not archived"`
			ShowDays  bool    `json:"showDays,omitempty" jsonschema:"showLast counts days instead of cards"`
			Done      bool    `json:"done,omitempty" jsonschema:"the cards in it are done, so nobody still has to do them"`
		}) (list, error) {
			l, err := s.boards.CreateList(ctx, in.BoardID, boards.NewList{Name: in.Name, Color: in.Color, CardLimit: in.CardLimit, ShowLast: in.ShowLast, ShowDays: in.ShowDays, Done: in.Done, Placement: in.to()})
			return toList(l), err
		})
	add(srv, repeats, "update_list", "Change a list", "Changes a list's name, color, card limit, how many cards show, whether those in it are done, or whether it starts collapsed.",
		func(ctx context.Context, in struct {
			ListID    core.ID `json:"listId"`
			Name      *string `json:"name,omitempty"`
			Color     *string `json:"color,omitempty" jsonschema:"none, sky, lime, amber, rose or lilac"`
			CardLimit *int    `json:"cardLimit,omitempty" jsonschema:"0 removes the limit"`
			ShowLast  *int    `json:"showLast,omitempty" jsonschema:"show only the last cards, for a list such as Done. The older ones are hidden, not archived. 0 shows all"`
			ShowDays  *bool   `json:"showDays,omitempty" jsonschema:"showLast counts days instead of cards"`
			Done      *bool   `json:"done,omitempty" jsonschema:"the cards in it are done, so nobody still has to do them"`
			Collapsed *bool   `json:"collapsed,omitempty" jsonschema:"for browsers that have not shown the list yet, the others remember their own"`
		}) (list, error) {
			l, err := s.boards.UpdateList(ctx, in.ListID, boards.ListPatch{Name: in.Name, Color: in.Color, CardLimit: in.CardLimit, ShowLast: in.ShowLast, ShowDays: in.ShowDays, Done: in.Done, Collapsed: in.Collapsed})
			return toList(l), err
		})
	add(srv, repeats, "move_list", "Move a list", "Moves a list to another place on its board.",
		func(ctx context.Context, in struct {
			place
			ListID core.ID `json:"listId"`
		}) (done, error) {
			_, err := s.boards.MoveList(ctx, in.ListID, in.to())
			return ok(err)
		})

	// Cards
	add(srv, changes, "create_card", "Add a card", "Adds a card to a list.",
		func(ctx context.Context, in struct {
			place
			ListID      core.ID `json:"listId" jsonschema:"ID, or its name if you also give boardId"`
			BoardID     core.ID `json:"boardId,omitempty" jsonschema:"ID or code"`
			Title       string  `json:"title"`
			Description string  `json:"description,omitempty" jsonschema:"Markdown"`
			Assignee    string  `json:"assignee,omitempty" jsonschema:"who gets it: somebody on the board or an agent of the same person, by name. me is you"`
		}) (placedCard, error) {
			c, err := s.boards.CreateCard(ctx, in.ListID, boards.NewCard{Board: in.BoardID, Title: in.Title, Description: in.Description, Assignee: in.Assignee, Placement: in.to()})
			return s.placed(c), err
		})
	add(srv, repeats, "update_card", "Change a card", "Changes a card's title, description, or assignee. The history keeps the last 100 descriptions. To change only a part of it, use update_cards.",
		func(ctx context.Context, in struct {
			CardID      core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			Title       *string `json:"title,omitempty"`
			Description *string `json:"description,omitempty" jsonschema:"Markdown. Replaces the whole description"`
			Assignee    *string `json:"assignee,omitempty" jsonschema:"who gets it: somebody on the board or an agent of the same person, by name. me is you, and empty is nobody"`
		}) (placedCard, error) {
			c, err := s.boards.ChangeCard(ctx, boards.CardChange{Card: in.CardID, CardPatch: boards.CardPatch{Title: in.Title, Description: in.Description}, Assignee: in.Assignee})
			return s.placed(c), err
		})
	add(srv, changes, "update_cards", "Change cards", "Changes, moves, assigns and comments on one or more cards in a single call, in the order given. If one change fails, none is made.",
		func(ctx context.Context, in struct {
			Cards []struct {
				place
				CardID      core.ID              `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
				Title       *string              `json:"title,omitempty"`
				Description *string              `json:"description,omitempty" jsonschema:"Markdown. Replaces the whole description"`
				Replace     []boards.Replacement `json:"replace,omitempty" jsonschema:"changes only these pieces of the description"`
				ListID      core.ID              `json:"listId,omitempty" jsonschema:"moves it to this list, by ID or name"`
				Assignee    *string              `json:"assignee,omitempty" jsonschema:"who gets it: somebody on the board or an agent of the same person, by name. me is you, and empty is nobody"`
				Comment     *string              `json:"comment,omitempty" jsonschema:"Markdown"`
			} `json:"cards" jsonschema:"at most 100"`
		}) (changedCards, error) {
			var all []boards.CardChange
			for _, c := range in.Cards {
				all = append(all, boards.CardChange{Card: c.CardID, CardPatch: boards.CardPatch{Title: c.Title, Description: c.Description, Replace: c.Replace},
					List: c.ListID, To: c.to(), Assignee: c.Assignee, Comment: c.Comment})
			}
			changed, err := s.boards.UpdateCards(ctx, all)
			out := changedCards{Cards: []changedCard{}}
			for _, c := range changed {
				x := changedCard{Code: c.Card.Code, Title: c.Card.Title, List: c.ListName}
				for _, m := range c.Comments {
					x.CommentIDs = append(x.CommentIDs, m.ID)
				}
				out.Cards = append(out.Cards, x)
			}
			return out, err
		})
	add(srv, repeats, "move_card", "Move a card", "Moves a card within its list, or to another list of the same board.",
		func(ctx context.Context, in struct {
			place
			CardID core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			ListID core.ID `json:"listId" jsonschema:"ID or name of the list it goes to"`
		}) (placedCard, error) {
			c, err := s.boards.MoveCard(ctx, in.CardID, in.ListID, in.to())
			return s.placed(c), err
		})
	add(srv, repeats, "working_on_card", "Show that you are working on a card", "Shows whoever has the card open that you are busy with it, right away and under your name. Use it first when something on a card makes you react and the answer takes more than a moment, so that they know it is coming. It ends once you comment on the card or change it, so if you move the card first, call this after the move. It isn't saved, and it wakes nobody.",
		func(ctx context.Context, in struct {
			CardID  core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			Minutes int     `json:"minutes,omitempty" jsonschema:"how long to show it, 5 when left out and 30 at most; call it again to keep it longer"`
			On      string  `json:"on,omitempty" jsonschema:"thinking when left out; comment or description while you write one"`
			Stop    bool    `json:"stop,omitempty" jsonschema:"stop showing it, when you won't answer after all"`
		}) (done, error) {
			if in.Stop {
				_, err := s.boards.DoneWorking(ctx, in.CardID)
				return ok(err)
			}
			// Far too many minutes would come out as a few of them.
			minutes := max(-1, min(in.Minutes, 60))
			_, err := s.boards.Working(ctx, in.CardID, in.On, time.Duration(minutes)*time.Minute)
			return ok(err)
		})
	add(srv, repeats, "restore_description", "Bring back an earlier description", "Replaces a card's description with the one from before a change. The current one stays in the history.",
		func(ctx context.Context, in entryID) (placedCard, error) {
			c, err := s.boards.RestoreDescription(ctx, in.HistoryID)
			return s.placed(c), err
		})

	// Checklists
	add(srv, changes, "create_checklist", "Add a checklist", "Adds a checklist to a card, with its items. If one item can't be saved, nothing is. Also the way to ask the person for several things: they tick each one.",
		func(ctx context.Context, in struct {
			CardID core.ID  `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			Name   string   `json:"name,omitempty" jsonschema:"Checklist when left out"`
			Items  []string `json:"items,omitempty" jsonschema:"at most 100"`
		}) (checklist, error) {
			if in.Name == "" {
				in.Name = "Checklist"
			}
			k, items, err := s.boards.CreateFullChecklist(ctx, in.CardID, in.Name, in.Items)
			out := checklist{ID: k.ID, Name: k.Name}
			for _, i := range items {
				out.Items = append(out.Items, item{ID: i.ID, Text: i.Text})
			}
			return out, err
		})
	add(srv, repeats, "rename_checklist", "Rename a checklist", "Changes a checklist's name.",
		func(ctx context.Context, in struct {
			ChecklistID core.ID `json:"checklistId"`
			Name        string  `json:"name"`
		}) (done, error) {
			_, err := s.boards.RenameChecklist(ctx, in.ChecklistID, in.Name)
			return ok(err)
		})
	add(srv, destroys, "delete_checklist", "Delete a checklist", "Deletes a checklist and its items, for good.",
		func(ctx context.Context, in struct {
			ChecklistID core.ID `json:"checklistId"`
		}) (done, error) {
			return ok(s.boards.DeleteChecklist(ctx, in.ChecklistID))
		})
	add(srv, changes, "add_checklist_item", "Add a checklist item", "Adds an item to a checklist.",
		func(ctx context.Context, in struct {
			ChecklistID core.ID `json:"checklistId"`
			Text        string  `json:"text"`
		}) (item, error) {
			i, err := s.boards.CreateItem(ctx, in.ChecklistID, nil, in.Text)
			return item{i.ID, i.Text, i.Done}, err
		})
	add(srv, repeats, "update_checklist_item", "Tick or change a checklist item", "Ticks, unticks or rewrites a checklist item.",
		func(ctx context.Context, in struct {
			ItemID core.ID `json:"itemId"`
			Done   *bool   `json:"done,omitempty"`
			Text   *string `json:"text,omitempty"`
		}) (item, error) {
			i, err := s.boards.UpdateItem(ctx, in.ItemID, boards.ItemPatch{Text: in.Text, Done: in.Done})
			return item{i.ID, i.Text, i.Done}, err
		})
	add(srv, destroys, "delete_checklist_item", "Delete a checklist item", "Deletes a checklist item, for good.",
		func(ctx context.Context, in struct {
			ItemID core.ID `json:"itemId"`
		}) (done, error) {
			return ok(s.boards.DeleteItem(ctx, in.ItemID))
		})

	// Comments
	add(srv, changes, "add_link", "Add a link", "Adds a link to a card, for a pull request, a page, or this discussion. The instructions of this server say where to find the address of a discussion. A card has each link once.",
		func(ctx context.Context, in struct {
			CardID core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			URL    string  `json:"url" jsonschema:"starts with https:// or http://, or is a ChatGPT discussion such as codex://threads/ID"`
			Name   string  `json:"name,omitempty" jsonschema:"what people read. Left out, it is the title of the page. Give one for a discussion, because its page needs a sign-in"`
		}) (link, error) {
			l, err := s.boards.CreateLink(ctx, in.CardID, nil, in.URL, in.Name)
			return link{l.ID, l.URL, l.Name}, err
		})
	add(srv, destroys, "delete_link", "Remove a link", "Removes a link from a card, for good.",
		func(ctx context.Context, in struct {
			LinkID core.ID `json:"linkId"`
		}) (done, error) {
			return ok(s.boards.DeleteLink(ctx, in.LinkID))
		})
	add(srv, changes, "add_comment", "Add a comment", "Adds a comment to a card. To also move the card, use update_cards.",
		func(ctx context.Context, in struct {
			CardID core.ID `json:"cardId" jsonschema:"ID or code, such as HOME-42"`
			Text   string  `json:"text" jsonschema:"Markdown"`
		}) (written, error) {
			m, err := s.boards.CreateComment(ctx, in.CardID, nil, in.Text)
			return toWritten(ctx, m), err
		})
	type commentID struct {
		CommentID core.ID `json:"commentId"`
	}
	add(srv, repeats, "update_comment", "Edit a comment", "Replaces the text of a comment.",
		func(ctx context.Context, in struct {
			CommentID core.ID `json:"commentId"`
			Text      string  `json:"text" jsonschema:"Markdown"`
		}) (written, error) {
			m, err := s.boards.UpdateComment(ctx, in.CommentID, in.Text)
			return toWritten(ctx, m), err
		})
	add(srv, destroys, "delete_comment", "Delete a comment", "Deletes a comment, for good.",
		func(ctx context.Context, in commentID) (done, error) {
			return ok(s.boards.DeleteComment(ctx, in.CommentID))
		})

	s.fileTools(srv)

	// Archive
	type thing struct {
		Type string  `json:"type" jsonschema:"card, list or board"`
		ID   core.ID `json:"id" jsonschema:"ID, or code for a card or board"`
	}
	choose := func(card, list, board func(context.Context, core.ID) error) func(context.Context, thing) (done, error) {
		all := map[string]func(context.Context, core.ID) error{"card": card, "list": list, "board": board}
		return func(ctx context.Context, in thing) (done, error) {
			fn := all[in.Type]
			if fn == nil {
				return done{}, core.Invalid("The type must be card, list or board.")
			}
			return ok(fn(ctx, in.ID))
		}
	}
	add(srv, changes, "archive", "Archive a card, list or board", "Moves a card, list or board to the archive. A list takes its cards along. The restore tool brings it back.",
		choose(s.boards.ArchiveCard, s.boards.ArchiveList, s.boards.ArchiveBoard))
	add(srv, changes, "restore", "Restore from the archive", "Brings back an archived card, list or board. A card goes to the end of its list and a list to the end of its board.",
		choose(s.boards.RestoreCard, s.boards.RestoreList, s.boards.RestoreBoard))
	add(srv, destroys, "delete", "Delete from the archive", "Deletes an archived card, list or board and everything in it, for good. A list takes the cards with it that were archived earlier too. This can't be undone.",
		choose(s.boards.DeleteCard, s.boards.DeleteList, s.boards.DeleteBoard))
}

func progress(c boards.Card) string { return fmt.Sprintf("%d/%d", c.ItemsDone, c.ItemsTotal) }
