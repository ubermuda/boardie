package api

import (
	"context"
	"slices"
	"time"

	"github.com/danielgtaylor/huma/v2"

	"github.com/ubermuda/boardie/internal/attachments"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

type Placement struct {
	After *core.ID `json:"after,omitempty" doc:"Put it right after this one, by ID. For cards, a code works too"`
	First bool     `json:"first,omitempty" doc:"Put it first. Without after or first, it goes last."`
}

func (p Placement) to() boards.Placement { return boards.Placement{After: p.After, First: p.First} }

type ChosenID struct {
	ID *core.ID `json:"id,omitempty" format:"uuid" doc:"Choose the ID yourself, so you know it before the answer arrives"`
}

type CardChange struct {
	Placement
	CardID      core.ID              `json:"cardId" doc:"ID or code"`
	Title       *string              `json:"title,omitempty"`
	Description *string              `json:"description,omitempty" doc:"Markdown"`
	Replace     []boards.Replacement `json:"replace,omitempty" maxItems:"50" doc:"Change only these pieces of the description"`
	ListID      core.ID              `json:"listId,omitempty" doc:"Move it to this list of the same board, by ID or name. With only after or first, it moves within its list"`
	Assignee    *string              `json:"assignee,omitempty" doc:"Who gets it: somebody on the board, or one of your own agents and scripts, by ID or name. It can also be me. Empty is nobody"`
	Comment     *string              `json:"comment,omitempty" doc:"Markdown. Added after the rest"`
}

const (
	inBoards = "Boards"
	inLists  = "Lists"
	inCards  = "Cards"
	inArch   = "Archive"
)

func (s *Server) boardRoutes(api huma.API) {
	b := func() *boards.Service { return s.Boards }

	// Boards
	add(api, operation("GET", "/boards", "list-boards", inBoards, "List boards", "Boards that are not archived, in the order that you gave them. Those you haven’t placed come last, oldest first."),
		func(ctx context.Context, _ *none) ([]boards.BoardSummary, error) { return b().Boards(ctx) })
	add(api, operation("POST", "/boards", "create-board", inBoards, "Create a board", "It starts with the lists To do, Doing and Done, unless you name others. Done then shows only its last 20 cards."),
		func(ctx context.Context, in *struct {
			Body struct {
				ChosenID
				Name    string    `json:"name"`
				Code    string    `json:"code,omitempty" doc:"2 to 10 letters and digits, starting with a letter. Made from the name when left out"`
				Color   string    `json:"color,omitempty" enum:"blue,plum,forest,coral,yellow,teal,lime,rose"`
				Lists   []string  `json:"lists,omitempty" maxItems:"50" doc:"Names of its lists"`
				ListIDs []core.ID `json:"listIds,omitempty" maxItems:"50" doc:"IDs for its lists, in the same order"`
			}
		}) (boards.Board, error) {
			return b().CreateBoard(ctx, boards.NewBoard{ID: in.Body.ID, Name: in.Body.Name, Code: in.Body.Code, Color: in.Body.Color, Lists: in.Body.Lists, ListIDs: in.Body.ListIDs})
		})
	add(api, operation("GET", "/boards/{id}", "get-board", inBoards, "Get a board", "The board with its lists and the front of its cards. It can also be only some of the lists, and with what is on their cards."),
		func(ctx context.Context, in *struct {
			ByBoard
			List    []string `query:"list,explode" doc:"Only this list, by ID or name. Repeat it for more"`
			Include []string `query:"include" enum:"descriptions,comments" doc:"Also the descriptions of the cards, the comments on them, or both with a comma in between"`
			Recent  bool     `query:"recent" doc:"Leave out the older cards of lists that show only their last ones. A list that you ask for by name always has all of them"`
		}) (boards.BoardView, error) {
			return b().BoardPart(ctx, in.ID, boards.Part{Lists: in.List, Descriptions: slices.Contains(in.Include, "descriptions"), Comments: slices.Contains(in.Include, "comments"), Recent: in.Recent})
		})
	add(api, operation("GET", "/boards/{id}/activity", "get-activity", inBoards, "See what was done on a board", "The latest 500 events at most, without the changes themselves. Events are kept for 7 days."),
		func(ctx context.Context, in *struct {
			ByBoard
			After  int64 `query:"after" minimum:"0" doc:"Only events after this sequence number"`
			Before int64 `query:"before" minimum:"0" doc:"Only events before this sequence number, to go further back"`
			Unseen bool  `query:"unseen" doc:"Only what agents and scripts did that the person hasn't seen yet. Can't be used together with after or before"`
		}) (v boards.Activity, err error) {
			switch {
			case in.Unseen && (in.After > 0 || in.Before > 0):
				return v, core.Invalid("Use unseen without after or before.")
			case in.Unseen:
				return b().Unseen(ctx, in.ID)
			}
			return b().Activity(ctx, in.ID, in.After, in.Before)
		})
	do(api, operation("POST", "/boards/{id}/activity/seen", "see-activity", inBoards, "Mark what was done on a board as seen", "The web app does this for what happens while the board is in front, and when the message about it is closed. Only a person can do this."),
		func(ctx context.Context, in *struct {
			ByBoard
			Body core.Seen
		}) error {
			if err := person(ctx); err != nil {
				return err
			}
			return b().See(ctx, in.ID, in.Body)
		})
	add(api, operation("PATCH", "/boards/{id}", "update-board", inBoards, "Change a board", "Its name, color or code. After a new code, links with the old one keep working, and no other board can take it."),
		func(ctx context.Context, in *struct {
			ByBoard
			Body struct {
				Name  *string `json:"name,omitempty"`
				Code  *string `json:"code,omitempty" doc:"2 to 10 letters and digits, starting with a letter"`
				Color *string `json:"color,omitempty" enum:"blue,plum,forest,coral,yellow,teal,lime,rose"`
			}
		}) (boards.Board, error) {
			return b().UpdateBoard(ctx, in.ID, boards.BoardPatch(in.Body))
		})
	do(api, operation("POST", "/boards/{id}/move", "move-board", inBoards, "Move a board among yours", "Everyone has their own order, which is the same on all their devices. It changes nothing for the others on the board, so being able to see it is enough. For an agent or script, it is the order of whoever connected it."),
		func(ctx context.Context, in *struct {
			ByBoard
			Body Placement
		}) error {
			return b().MoveBoard(ctx, in.ID, in.Body.to())
		})
	do(api, operation("POST", "/boards/{id}/archive", "archive-board", inArch, "Archive a board", ""),
		func(ctx context.Context, in *ByBoard) error { return b().ArchiveBoard(ctx, in.ID) })
	do(api, operation("POST", "/boards/{id}/restore", "restore-board", inArch, "Restore a board", ""),
		func(ctx context.Context, in *ByBoard) error { return b().RestoreBoard(ctx, in.ID) })
	do(api, operation("DELETE", "/boards/{id}", "delete-board", inArch, "Delete an archived board", "Deletes everything on it, for good."),
		func(ctx context.Context, in *ByBoard) error { return b().DeleteBoard(ctx, in.ID) })

	// Lists
	add(api, operation("GET", "/lists/{id}/cards", "latest-cards", inLists, "Get the latest cards of a list", "The front of its cards, 100 at a time, by when they came into the list."),
		func(ctx context.Context, in *struct {
			ByID
			From string `query:"from" doc:"What older said, on the board or in the answer before. Without it, it starts with the latest card"`
		}) (boards.LatestCards, error) {
			return b().LatestCards(ctx, in.ID, in.From)
		})
	add(api, operation("POST", "/boards/{id}/lists", "create-list", inLists, "Add a list", ""),
		func(ctx context.Context, in *struct {
			ByBoard
			Body struct {
				ChosenID
				Placement
				Name      string `json:"name"`
				Color     string `json:"color,omitempty" enum:"none,sky,lime,amber,rose,lilac"`
				CardLimit int    `json:"cardLimit,omitempty" minimum:"0"`
				ShowLast  int    `json:"showLast,omitempty" minimum:"0" doc:"Show only the last cards, and hide the older ones"`
				ShowDays  bool   `json:"showDays,omitempty" doc:"Count days instead of cards"`
				Done      bool   `json:"done,omitempty" doc:"The cards in it are done"`
			}
		}) (boards.List, error) {
			i := in.Body
			return b().CreateList(ctx, in.ID, boards.NewList{ID: i.ID, Name: i.Name, Color: i.Color, CardLimit: i.CardLimit, ShowLast: i.ShowLast, ShowDays: i.ShowDays, Done: i.Done, Placement: i.to()})
		})
	add(api, operation("PATCH", "/lists/{id}", "update-list", inLists, "Change a list", "Its name, color, card limit, how many cards show, whether those in it are done, or whether it starts collapsed."),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				Name      *string `json:"name,omitempty"`
				Color     *string `json:"color,omitempty" enum:"none,sky,lime,amber,rose,lilac"`
				CardLimit *int    `json:"cardLimit,omitempty" minimum:"0" doc:"0 removes the limit"`
				ShowLast  *int    `json:"showLast,omitempty" minimum:"0" doc:"Show only the last cards, and hide the older ones. 0 shows all"`
				ShowDays  *bool   `json:"showDays,omitempty" doc:"Count days instead of cards"`
				Done      *bool   `json:"done,omitempty" doc:"The cards in it are done, so they are left out of what people still have to do"`
				Collapsed *bool   `json:"collapsed,omitempty" doc:"For browsers that haven't shown the list yet. The others remember their own."`
			}
		}) (boards.List, error) {
			return b().UpdateList(ctx, in.ID, boards.ListPatch(in.Body))
		})
	add(api, operation("POST", "/lists/{id}/move", "move-list", inLists, "Move a list", ""),
		func(ctx context.Context, in *struct {
			ByID
			Body Placement
		}) (boards.List, error) {
			return b().MoveList(ctx, in.ID, in.Body.to())
		})
	do(api, operation("POST", "/lists/{id}/archive", "archive-list", inArch, "Archive a list", "Its cards go with it."),
		func(ctx context.Context, in *ByID) error { return b().ArchiveList(ctx, in.ID) })
	do(api, operation("POST", "/lists/{id}/restore", "restore-list", inArch, "Restore a list", ""),
		func(ctx context.Context, in *ByID) error { return b().RestoreList(ctx, in.ID) })
	do(api, operation("DELETE", "/lists/{id}", "delete-list", inArch, "Delete an archived list", "Deletes its cards too, for good, also those that were archived before it."),
		func(ctx context.Context, in *ByID) error { return b().DeleteList(ctx, in.ID) })

	// Cards
	add(api, operation("POST", "/lists/{id}/cards", "create-card", inCards, "Add a card", ""),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				ChosenID
				Placement
				Title       string `json:"title"`
				Description string `json:"description,omitempty" doc:"Markdown"`
				Assignee    string `json:"assignee,omitempty" doc:"Who gets it: somebody on the board, or one of your own agents and scripts, by ID or name. It can also be me"`
			}
		}) (boards.Card, error) {
			i := in.Body
			return b().CreateCard(ctx, in.ID, boards.NewCard{ID: i.ID, Title: i.Title, Description: i.Description, Assignee: i.Assignee, Placement: i.to()})
		})
	add(api, operation("GET", "/cards", "find-cards", inCards, "Find cards", "Cards that have every word somewhere: in the title, the description, a comment, or a checklist. At most 25, and nothing from the archive."),
		func(ctx context.Context, in *struct {
			Text  string  `query:"text" required:"true" doc:"Words, or parts of words. Capitals don’t matter"`
			Board core.ID `query:"board" doc:"Only on this board, by ID or code"`
		}) (boards.Found, error) {
			return b().FindCards(ctx, in.Board, in.Text)
		})
	add(api, operation("GET", "/cards/assigned", "assigned-cards", inCards, "Get your cards", "What is assigned to you, from all your boards, and nothing from the archive. What was assigned or commented on last is first, at most 500. Cards in lists that mean done are only counted, unless you ask for one of those lists. An agent or script gets what is assigned to itself, or with person what is assigned to whoever connected it."),
		func(ctx context.Context, in *struct {
			Person bool    `query:"person" doc:"For an agent or script: what is assigned to whoever connected it"`
			List   core.ID `query:"list" doc:"Only those in this list, by ID, also when it means done"`
		}) (boards.Assigned, error) {
			return b().Assigned(ctx, in.Person, in.List)
		})
	add(api, operation("PATCH", "/cards", "update-cards", inCards, "Change several cards", "Changes, moves, assigns, and comments on up to 100 cards, in the order given. Either everything is saved or nothing: when one change fails, the message says which card it was. A card can also be changed, moved, and commented on at once this way."),
		func(ctx context.Context, in *struct {
			Body struct {
				Cards []CardChange `json:"cards" minItems:"1" maxItems:"100"`
			}
		}) ([]boards.ChangedCard, error) {
			var all []boards.CardChange
			for _, c := range in.Body.Cards {
				all = append(all, boards.CardChange{Card: c.CardID, CardPatch: boards.CardPatch{Title: c.Title, Description: c.Description, Replace: c.Replace},
					List: c.ListID, To: c.to(), Assignee: c.Assignee, Comment: c.Comment})
			}
			return b().UpdateCards(ctx, all)
		})
	add(api, operation("GET", "/cards/{id}", "get-card", inCards, "Get a card", "Everything on the card."),
		func(ctx context.Context, in *ByCard) (CardView, error) { return s.Card(ctx, in.ID) })
	add(api, operation("PATCH", "/cards/{id}", "update-card", inCards, "Change a card", "Its title, description, or who has it. The description from before is kept in the history, which has the last 100 of them."),
		func(ctx context.Context, in *struct {
			ByCard
			Body struct {
				Title       *string              `json:"title,omitempty"`
				Description *string              `json:"description,omitempty" doc:"Markdown"`
				Replace     []boards.Replacement `json:"replace,omitempty" maxItems:"50" doc:"Change only these pieces of the description, instead of all of it"`
				Assignee    *string              `json:"assignee,omitempty" doc:"Who gets it: somebody on the board, or one of your own agents and scripts, by ID or name. It can also be me. Empty is nobody"`
			}
		}) (boards.Card, error) {
			i := in.Body
			p := boards.CardPatch{Title: i.Title, Description: i.Description, Replace: i.Replace}
			if i.Assignee == nil {
				return b().UpdateCard(ctx, in.ID, p)
			}
			return b().ChangeCard(ctx, boards.CardChange{Card: in.ID, CardPatch: p, Assignee: i.Assignee})
		})
	add(api, operation("POST", "/cards/{id}/move", "move-card", inCards, "Move a card", "Within its list, or to another list of the same board."),
		func(ctx context.Context, in *struct {
			ByCard
			Body struct {
				Placement
				ListID core.ID `json:"listId" minLength:"1" doc:"ID or name of the list"`
			}
		}) (boards.Card, error) {
			return b().MoveCard(ctx, in.ID, in.Body.ListID, in.Body.to())
		})
	do(api, operation("POST", "/cards/{id}/working", "show-working", inCards, "Show that you are working on a card", "Whoever has the card open sees it at once, with your name. It isn’t saved. It goes away by itself after a while, and once you did what it is about. Call it again to keep it longer."),
		func(ctx context.Context, in *struct {
			ByCard
			Body struct {
				On      string `json:"on,omitempty" enum:"thinking,comment,description" default:"thinking" doc:"What you are busy with. The sign for a comment goes away once you add one, the one for the description once you change the card, and thinking with any change to the card."`
				Seconds int    `json:"seconds,omitempty" minimum:"1" maximum:"1800" doc:"How long to show it. Without it, that is 5 minutes for agents and scripts. For a person it is 15 seconds with a comment, and 2 minutes with the description."`
			}
		}) error {
			_, err := b().Working(ctx, in.ID, in.Body.On, time.Duration(in.Body.Seconds)*time.Second)
			return err
		})
	do(api, operation("DELETE", "/cards/{id}/working", "stop-working", inCards, "Stop showing that you are working on a card", ""),
		func(ctx context.Context, in *ByCard) error {
			_, err := b().DoneWorking(ctx, in.ID)
			return err
		})
	do(api, operation("POST", "/cards/{id}/archive", "archive-card", inArch, "Archive a card", ""),
		func(ctx context.Context, in *ByCard) error { return b().ArchiveCard(ctx, in.ID) })
	do(api, operation("POST", "/cards/{id}/restore", "restore-card", inArch, "Restore a card", ""),
		func(ctx context.Context, in *ByCard) error { return b().RestoreCard(ctx, in.ID) })
	do(api, operation("DELETE", "/cards/{id}", "delete-card", inArch, "Delete an archived card", "For good."),
		func(ctx context.Context, in *ByCard) error { return b().DeleteCard(ctx, in.ID) })

	// History
	add(api, operation("GET", "/cards/{id}/history", "get-card-history", inCards, "Get more of a card’s history", "Newest first, 50 at a time."),
		func(ctx context.Context, in *struct {
			ByCard
			Before core.ID `query:"before" format:"uuid" doc:"Only entries older than this one"`
		}) ([]boards.HistoryEntry, error) {
			return b().History(ctx, in.ID, in.Before)
		})
	add(api, operation("GET", "/history/{id}/description", "get-earlier-description", inCards, "Get an earlier description", "For history entries that have hasPrevious. Each card keeps its last 100."),
		func(ctx context.Context, in *ByID) (boards.Description, error) {
			return b().PreviousDescription(ctx, in.ID)
		})
	add(api, operation("POST", "/history/{id}/restore", "restore-description", inCards, "Bring back an earlier description", ""),
		func(ctx context.Context, in *ByID) (boards.Card, error) { return b().RestoreDescription(ctx, in.ID) })

	// Checklists
	add(api, operation("POST", "/cards/{id}/checklists", "create-checklist", inCards, "Add a checklist", ""),
		func(ctx context.Context, in *struct {
			ByCard
			Body struct {
				ChosenID
				Name string `json:"name"`
			}
		}) (boards.Checklist, error) {
			return b().CreateChecklist(ctx, in.ID, in.Body.ID, in.Body.Name)
		})
	add(api, operation("PATCH", "/checklists/{id}", "update-checklist", inCards, "Rename a checklist", ""),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				Name string `json:"name"`
			}
		}) (boards.Checklist, error) {
			return b().RenameChecklist(ctx, in.ID, in.Body.Name)
		})
	do(api, operation("DELETE", "/checklists/{id}", "delete-checklist", inCards, "Delete a checklist", ""),
		func(ctx context.Context, in *ByID) error { return b().DeleteChecklist(ctx, in.ID) })
	add(api, operation("POST", "/checklists/{id}/items", "create-item", inCards, "Add a checklist item", ""),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				ChosenID
				Text string `json:"text"`
			}
		}) (boards.Item, error) {
			return b().CreateItem(ctx, in.ID, in.Body.ID, in.Body.Text)
		})
	add(api, operation("PATCH", "/items/{id}", "update-item", inCards, "Tick or change a checklist item", ""),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				Text *string `json:"text,omitempty"`
				Done *bool   `json:"done,omitempty"`
			}
		}) (boards.Item, error) {
			return b().UpdateItem(ctx, in.ID, boards.ItemPatch(in.Body))
		})
	do(api, operation("DELETE", "/items/{id}", "delete-item", inCards, "Delete a checklist item", ""),
		func(ctx context.Context, in *ByID) error { return b().DeleteItem(ctx, in.ID) })

	// Links
	add(api, operation("POST", "/cards/{id}/links", "create-link", inCards, "Add a link", "To a discussion with an agent, a pull request, or any page. A card has each link once, and at most 100."),
		func(ctx context.Context, in *struct {
			ByCard
			Body struct {
				ChosenID
				URL  string `json:"url" doc:"Starts with https:// or http://, or is a ChatGPT discussion such as codex://threads/ID"`
				Name string `json:"name,omitempty" doc:"Without it, the server asks the page for its title, which can take a few seconds. When the page gives none, it is the name of the site"`
			}
		}) (boards.Link, error) {
			return b().CreateLink(ctx, in.ID, in.Body.ID, in.Body.URL, in.Body.Name)
		})
	add(api, operation("POST", "/cards/{id}/links/title", "get-link-title", inCards, "Get the title of a page to link to", "Saves nothing. The server asks the page and follows redirects, for 5 seconds at most."),
		func(ctx context.Context, in *struct {
			ByCard
			Body struct {
				URL string `json:"url"`
			}
		}) (LinkTitle, error) {
			title, err := b().LinkTitle(ctx, in.ID, in.Body.URL)
			return LinkTitle{title}, err
		})
	do(api, operation("DELETE", "/links/{id}", "delete-link", inCards, "Remove a link", ""),
		func(ctx context.Context, in *ByID) error { return b().DeleteLink(ctx, in.ID) })

	// Comments
	add(api, operation("POST", "/cards/{id}/comments", "create-comment", inCards, "Add a comment", ""),
		func(ctx context.Context, in *struct {
			ByCard
			Body struct {
				ChosenID
				Text string `json:"text" doc:"Markdown"`
			}
		}) (boards.Comment, error) {
			return b().CreateComment(ctx, in.ID, in.Body.ID, in.Body.Text)
		})
	add(api, operation("PATCH", "/comments/{id}", "update-comment", inCards, "Edit a comment", ""),
		func(ctx context.Context, in *struct {
			ByID
			Body struct {
				Text string `json:"text" doc:"Markdown"`
			}
		}) (boards.Comment, error) {
			return b().UpdateComment(ctx, in.ID, in.Body.Text)
		})
	do(api, operation("DELETE", "/comments/{id}", "delete-comment", inCards, "Delete a comment", ""),
		func(ctx context.Context, in *ByID) error { return b().DeleteComment(ctx, in.ID) })

	// Archive
	add(api, operation("GET", "/archive", "list-archive", inArch, "List archived cards, lists and boards", "Latest first, 50 at a time."),
		func(ctx context.Context, in *struct {
			Type   string    `query:"type" enum:"card,list,board" doc:"Only this type"`
			Before time.Time `query:"before" doc:"Only what was archived before this time"`
		}) ([]boards.ArchivedItem, error) {
			return b().Archived(ctx, in.Type, in.Before, 50)
		})
}

type LinkTitle struct {
	Title string `json:"title" doc:"Empty when the page gives none"`
}

// CardView is the whole card, put together from the modules that own its parts.
type CardView struct {
	boards.CardView
	Attachments []attachments.Attachment `json:"attachments"`
}

// Card reads a whole card.
func (s *Server) Card(ctx context.Context, ref core.ID) (CardView, error) {
	c, err := s.Boards.Card(ctx, ref)
	if err != nil {
		return CardView{}, err
	}
	// Read after the rest: the live stream repeats what changed in between.
	files, err := s.Attachments.OnCard(ctx, c.Card.ID)
	return CardView{c, files}, err
}
