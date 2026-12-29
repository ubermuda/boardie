// Package boards owns boards, lists, cards, checklists, comments, card history
// and the archive. It knows nothing about the database, the API or MCP.
package boards

import (
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

type Board struct {
	ID         core.ID    `json:"id"`
	Code       string     `json:"code" doc:"Short code, such as HOME. Works wherever the ID does. Its page is /b/HOME"`
	Name       string     `json:"name"`
	Color      string     `json:"color" enum:"blue,plum,forest,coral,yellow,teal,lime,rose"`
	CreatedAt  time.Time  `json:"createdAt"`
	ArchivedAt *time.Time `json:"archivedAt,omitempty"`
}

// Member is somebody on a board.
type Member struct {
	core.PersonRef
	Role    core.Role `json:"role" enum:"read,write,admin" doc:"What they may do there: only look, also change cards and lists, or also share, rename, archive, and delete the board"`
	Invited bool      `json:"invited,omitempty" doc:"True until they come in with their invite"`
}

type BoardSummary struct {
	Board
	Role         core.Role `json:"role" enum:"read,write,admin" doc:"What you may do on it"`
	People       []Member  `json:"people" doc:"Everyone on it, you included"`
	CardsPerList []int     `json:"cardsPerList" doc:"Number of cards in each list, in list order"`
	Place        int       `json:"place,omitempty" doc:"Where you put it among your boards, from 1. Left out for a board that you haven’t placed, which comes after the others"`
}

type List struct {
	ID         core.ID    `json:"id"`
	BoardID    core.ID    `json:"boardId"`
	Name       string     `json:"name"`
	Color      string     `json:"color" enum:"none,sky,lime,amber,rose,lilac"`
	CardLimit  int        `json:"cardLimit" doc:"0 means no limit"`
	ShowLast   int        `json:"showLast" doc:"The web app shows only this many cards, the last that came in, and hides the older ones. 0 shows all. The API has all of them, unless you ask for recent ones"`
	ShowDays   bool       `json:"showDays" doc:"True when showLast is a number of days instead of cards"`
	Done       bool       `json:"done" doc:"The cards in it are done, so they are left out of what people still have to do"`
	Collapsed  bool       `json:"collapsed" doc:"How it starts in a browser that hasn't shown it yet"`
	Position   string     `json:"position" doc:"Sorts the lists of a board, compared byte by byte"`
	ArchivedAt *time.Time `json:"archivedAt,omitempty"`
}

// Card is what the front of a card shows.
type Card struct {
	ID             core.ID        `json:"id"`
	Code           string         `json:"code" doc:"Code of its board and its number there, such as HOME-42. Works wherever the ID does. Its page is /b/HOME-42"`
	BoardID        core.ID        `json:"boardId"`
	ListID         core.ID        `json:"listId"`
	Title          string         `json:"title"`
	Position       string         `json:"position" doc:"Sorts the cards of a list, compared byte by byte"`
	HasDescription bool           `json:"hasDescription"`
	ItemsDone      int            `json:"itemsDone" doc:"Ticked checklist items"`
	ItemsTotal     int            `json:"itemsTotal"`
	Comments       int            `json:"comments"`
	Attachments    int            `json:"attachments"`
	Assignee       *core.ActorRef `json:"assignee,omitempty" doc:"Who has this card: a person, or an agent or script. Left out when nobody does"`
	CreatedAt      time.Time      `json:"createdAt"`
	InListSince    time.Time      `json:"inListSince" doc:"When it came into its list"`
	AssignedAt     *time.Time     `json:"assignedAt,omitempty" doc:"When its assignee got it"`
	ArchivedAt     *time.Time     `json:"archivedAt,omitempty"`
}

type Description struct {
	CardID core.ID `json:"cardId"`
	Text   string  `json:"text" doc:"Markdown"`
}

type Checklist struct {
	ID       core.ID `json:"id"`
	CardID   core.ID `json:"cardId"`
	Name     string  `json:"name"`
	Position string  `json:"position"`
}

type Item struct {
	ID          core.ID `json:"id"`
	ChecklistID core.ID `json:"checklistId"`
	CardID      core.ID `json:"cardId"`
	Text        string  `json:"text"`
	Done        bool    `json:"done"`
	Position    string  `json:"position"`
}

// Link leads from a card to something elsewhere, such as a discussion with an agent, a pull
// request, or a page.
type Link struct {
	ID        core.ID   `json:"id"`
	CardID    core.ID   `json:"cardId"`
	URL       string    `json:"url"`
	Name      string    `json:"name"`
	CreatedAt time.Time `json:"createdAt"`
}

type Comment struct {
	ID        core.ID       `json:"id"`
	CardID    core.ID       `json:"cardId"`
	Author    core.ActorRef `json:"author"`
	Text      string        `json:"text"`
	CreatedAt time.Time     `json:"createdAt"`
	EditedAt  *time.Time    `json:"editedAt,omitempty"`
}

type HistoryEntry struct {
	ID     core.ID       `json:"id"`
	CardID core.ID       `json:"cardId"`
	Actor  core.ActorRef `json:"actor"`
	Text   string        `json:"text" doc:"Reads after the name, for example: moved this card to Done"`
	At     time.Time     `json:"at"`
	// HasPrevious says an earlier description is kept with this entry.
	HasPrevious bool `json:"hasPrevious,omitempty" doc:"True when this entry keeps the description from before the change"`
}

type BoardView struct {
	Seq    int64     `json:"seq" doc:"Last event included. Follow the event stream from here."`
	Board  Board     `json:"board"`
	Role   core.Role `json:"role" enum:"read,write,admin" doc:"What you may do on it"`
	People []Member  `json:"people" doc:"Everyone on it, you included"`
	Lists  []List    `json:"lists"`
	Cards  []Card    `json:"cards"`
	Older  []Older   `json:"older,omitempty" doc:"What lists left out, when only recent cards were asked for"`
	// Only when asked for.
	Descriptions []Description `json:"descriptions,omitempty" doc:"Of the cards that have one, when asked for"`
	Comments     []Comment     `json:"comments,omitempty" doc:"On all these cards, oldest first, when asked for"`
}

type CardView struct {
	Seq         int64          `json:"seq" doc:"Last event included. Follow the event stream from here."`
	Card        Card           `json:"card"`
	ListName    string         `json:"listName" doc:"Name of the list it is in"`
	Description string         `json:"description" doc:"Markdown"`
	Checklists  []Checklist    `json:"checklists"`
	Items       []Item         `json:"items"`
	Links       []Link         `json:"links" doc:"Newest first"`
	Comments    []Comment      `json:"comments"`
	History     []HistoryEntry `json:"history" doc:"Newest first, at most 50. Older entries have their own address."`
}

type FoundCard struct {
	Card
	ListName  string `json:"listName"`
	BoardName string `json:"boardName"`
}

type Found struct {
	Cards []FoundCard `json:"cards" doc:"Those with all words in the title first, then the newest first"`
	More  bool        `json:"more" doc:"True when there are others, which more words can bring up"`
}

type ArchivedItem struct {
	Type         string    `json:"type" enum:"card,list,board"`
	ID           core.ID   `json:"id"`
	Code         string    `json:"code,omitempty" doc:"For cards and boards"`
	Name         string    `json:"name"`
	BoardID      core.ID   `json:"boardId"`
	BoardName    string    `json:"boardName"`
	ListName     string    `json:"listName,omitempty" doc:"For cards, the list it was in"`
	Count        int       `json:"count" doc:"Cards in an archived list that come back with it, or lists in an archived board"`
	Earlier      int       `json:"earlier" doc:"For lists, how many more cards it has that were archived before it. Restoring the list leaves them in the archive, and deleting it deletes them too"`
	EarlierNames []string  `json:"earlierNames,omitempty" doc:"The titles of those cards, latest first, at most 3"`
	ArchivedAt   time.Time `json:"archivedAt"`
}

var (
	BoardColors = []string{"blue", "plum", "forest", "coral", "yellow", "teal", "lime", "rose"}
	ListColors  = []string{"none", "sky", "lime", "amber", "rose", "lilac"}
	firstLists  = []string{"To do", "Doing", "Done"}
)

const (
	HistoryPage = 50
	// firstShown is how many cards the last of firstLists shows. Done only gets longer.
	firstShown = 20
)
