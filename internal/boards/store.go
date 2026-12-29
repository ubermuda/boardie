package boards

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Store is what this module needs from a database. Lookups take a person and are
// limited to the boards they are on. They return a core not-found error when nothing
// matches, and take part in the transaction carried by ctx. The codes of boards are
// the same for everybody, so those go by the owner of the install.
type Store interface {
	// Boards returns them in the order that the person gave them.
	Boards(ctx context.Context, person core.ID) ([]BoardSummary, error)
	// Board also returns what the person may do there.
	Board(ctx context.Context, person, id core.ID) (Board, core.Role, error)
	BoardPeople(ctx context.Context, board core.ID) ([]Member, error)
	// AllBoardPeople has everyone on each board that a person is on.
	AllBoardPeople(ctx context.Context, person core.ID) (map[core.ID][]Member, error)
	// BoardsOf returns the boards a person is on, archived ones too, and whether nobody
	// else is an admin there. Somebody who hasn't come in yet doesn't count.
	BoardsOf(ctx context.Context, person core.ID) (map[core.ID]bool, error)
	SetBoardPerson(ctx context.Context, board, person core.ID, role core.Role) error
	// PlaceBoard says where a board is among those of a person.
	PlaceBoard(ctx context.Context, board, person core.ID, place int) error
	RemoveBoardPerson(ctx context.Context, board, person core.ID) error
	// RenameEverywhere changes the name next to what a person did, and the lines of the
	// history that name them.
	RenameEverywhere(ctx context.Context, owner, person core.ID, name string, lines []Line) error
	// PersonRef only finds people who belong to this owner.
	PersonRef(ctx context.Context, owner, id core.ID) (core.PersonRef, error)
	// BoardByCode takes the code a board has, and those it had before.
	BoardByCode(ctx context.Context, owner core.ID, code string) (core.ID, error)
	// ClaimCode gives a code to a board, unless another one has or had it, and
	// returns the board it belongs to.
	ClaimCode(ctx context.Context, owner, board core.ID, code string) (core.ID, error)
	Codes(ctx context.Context, owner core.ID) ([]string, error)
	// BoardLeftovers says whether events of a board with this ID are still kept, also after
	// it was deleted, and CardLeftovers whether attachments of a card are.
	BoardLeftovers(ctx context.Context, owner, id core.ID) (bool, error)
	CardLeftovers(ctx context.Context, id core.ID) (bool, error)
	InsertBoard(ctx context.Context, owner core.ID, b Board) error
	UpdateBoard(ctx context.Context, b Board) error
	DeleteBoard(ctx context.Context, id core.ID) error

	Lists(ctx context.Context, board core.ID) ([]List, error)
	// AllLists has the archived ones too, after the others.
	AllLists(ctx context.Context, board core.ID) ([]List, error)
	List(ctx context.Context, person, id core.ID) (List, error)
	InsertList(ctx context.Context, l List) error
	UpdateList(ctx context.Context, l List) error
	DeleteList(ctx context.Context, id core.ID) error
	// CardsIn returns the IDs of all cards in a list, in their order, and then the archived ones.
	CardsIn(ctx context.Context, list core.ID) ([]core.ID, error)

	// Cards returns the cards of a board that are not archived, nor in an archived list.
	Cards(ctx context.Context, board core.ID) ([]Card, error)
	// LatestCards returns those of a list that are not archived, the one that came in last
	// first. CountCards says how many there are from a card on.
	LatestCards(ctx context.Context, list core.ID, q Latest) ([]Card, error)
	CountCards(ctx context.Context, list core.ID, from Latest) (int, error)
	Card(ctx context.Context, person, id core.ID) (Card, error)
	// CardByCode finds a card by its number and a code its board has or had.
	CardByCode(ctx context.Context, owner core.ID, board string, number int) (core.ID, error)
	// InsertCard gives the card the next number of its board, and returns its code.
	InsertCard(ctx context.Context, c Card, description string) (code string, err error)
	UpdateCard(ctx context.Context, c Card) error
	DeleteCard(ctx context.Context, id core.ID) error
	// AssignedCards returns what somebody has on a board, archived cards too. For a
	// person, that includes what their agents and scripts have.
	AssignedCards(ctx context.Context, board core.ID, a core.ActorRef) ([]core.ID, error)
	// Assigned returns what somebody has on the boards that viewer sees, nothing archived.
	// What was assigned or commented on last comes first, each with its last comment.
	// Without a list, those in lists for cards that are done are left out, and AssignedDone
	// counts them.
	Assigned(ctx context.Context, viewer core.ID, a core.ActorRef, list *core.ID, limit int) ([]AssignedCard, error)
	AssignedDone(ctx context.Context, viewer core.ID, a core.ActorRef) ([]DoneCards, error)
	// AgentRefs returns the agents and scripts of a person.
	AgentRefs(ctx context.Context, person core.ID) ([]core.ActorRef, error)
	Description(ctx context.Context, card core.ID) (string, error)
	SetDescription(ctx context.Context, card core.ID, text string) error
	// CardPositionAfter returns the lowest position above pos in a list, or "".
	CardPositionAfter(ctx context.Context, list core.ID, pos string, except core.ID) (string, error)
	LastCardPosition(ctx context.Context, list, except core.ID) (string, error)
	// FindCards returns the cards that have every word, in small letters, in their
	// title, description, comments or checklists. Nothing archived. board is optional.
	FindCards(ctx context.Context, person core.ID, board *core.ID, words []string, limit int) ([]FoundCard, error)
	// Descriptions and ListComments are about the cards in a list that are not archived.
	Descriptions(ctx context.Context, list core.ID) ([]Description, error)
	ListComments(ctx context.Context, list core.ID) ([]Comment, error)
	// DescriptionsSize and ListCommentsSize say how many bytes those have to read, and
	// CommentsSize is the same for Comments.
	DescriptionsSize(ctx context.Context, list core.ID) (int64, error)
	ListCommentsSize(ctx context.Context, list core.ID) (int64, error)
	CommentsSize(ctx context.Context, card core.ID) (int64, error)
	ExistingCards(ctx context.Context, ids []core.ID) ([]core.ID, error)

	Checklists(ctx context.Context, card core.ID) ([]Checklist, error)
	Checklist(ctx context.Context, person, id core.ID) (Checklist, error)
	InsertChecklist(ctx context.Context, c Checklist) error
	UpdateChecklist(ctx context.Context, c Checklist) error
	DeleteChecklist(ctx context.Context, id core.ID) error
	Items(ctx context.Context, card core.ID) ([]Item, error)
	Item(ctx context.Context, person, id core.ID) (Item, error)
	InsertItem(ctx context.Context, i Item) error
	UpdateItem(ctx context.Context, i Item) error
	DeleteItem(ctx context.Context, id core.ID) error

	// Links returns the newest first.
	Links(ctx context.Context, card core.ID) ([]Link, error)
	Link(ctx context.Context, person, id core.ID) (Link, error)
	InsertLink(ctx context.Context, l Link) error
	DeleteLink(ctx context.Context, id core.ID) error

	Comments(ctx context.Context, card core.ID) ([]Comment, error)
	Comment(ctx context.Context, person, id core.ID) (Comment, error)
	InsertComment(ctx context.Context, c Comment) error
	UpdateComment(ctx context.Context, c Comment) error
	DeleteComment(ctx context.Context, id core.ID) error

	// History returns entries newest first, starting below before when it is set.
	History(ctx context.Context, card core.ID, before core.ID, limit int) ([]HistoryEntry, error)
	InsertHistory(ctx context.Context, h HistoryEntry, previous *string) error
	// ForgetDescriptions removes all but the newest descriptions kept with the
	// history of a card. The entries themselves stay.
	ForgetDescriptions(ctx context.Context, card core.ID, keep int) error
	// PreviousDescription returns the card and text kept with a history entry.
	PreviousDescription(ctx context.Context, person, entry core.ID) (card core.ID, text string, err error)

	// Archived has only what the person may bring back.
	Archived(ctx context.Context, person core.ID, kind string, before time.Time, limit int) ([]ArchivedItem, error)
}
