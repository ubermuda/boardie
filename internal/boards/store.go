package boards

import (
	"context"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Store is what this module needs from a database. Lookups are limited to one
// owner, return a core not-found error when nothing matches, and take part in
// the transaction carried by ctx.
type Store interface {
	Boards(ctx context.Context, owner core.ID) ([]BoardSummary, error)
	Board(ctx context.Context, owner, id core.ID) (Board, error)
	// BoardByCode takes the code a board has, and those it had before.
	BoardByCode(ctx context.Context, owner core.ID, code string) (core.ID, error)
	// ClaimCode gives a code to a board, unless another one has or had it, and
	// returns the board it belongs to.
	ClaimCode(ctx context.Context, owner, board core.ID, code string) (core.ID, error)
	Codes(ctx context.Context, owner core.ID) ([]string, error)
	InsertBoard(ctx context.Context, owner core.ID, b Board) error
	UpdateBoard(ctx context.Context, b Board) error
	DeleteBoard(ctx context.Context, id core.ID) error

	Lists(ctx context.Context, board core.ID) ([]List, error)
	List(ctx context.Context, owner, id core.ID) (List, error)
	InsertList(ctx context.Context, l List) error
	UpdateList(ctx context.Context, l List) error
	DeleteList(ctx context.Context, id core.ID) error

	// Cards returns the cards of a board that are not archived, nor in an archived list.
	Cards(ctx context.Context, board core.ID) ([]Card, error)
	Card(ctx context.Context, owner, id core.ID) (Card, error)
	// CardByCode finds a card by its number and a code its board has or had.
	CardByCode(ctx context.Context, owner core.ID, board string, number int) (core.ID, error)
	// InsertCard gives the card the next number of its board, and returns its code.
	InsertCard(ctx context.Context, c Card, description string) (code string, err error)
	UpdateCard(ctx context.Context, c Card) error
	DeleteCard(ctx context.Context, id core.ID) error
	Description(ctx context.Context, card core.ID) (string, error)
	SetDescription(ctx context.Context, card core.ID, text string) error
	// CardPositionAfter returns the lowest position above pos in a list, or "".
	CardPositionAfter(ctx context.Context, list core.ID, pos string, except core.ID) (string, error)
	LastCardPosition(ctx context.Context, list, except core.ID) (string, error)
	// FindCards returns the cards that have every word, in small letters, in their
	// title, description, comments or checklists. Nothing archived. board is optional.
	FindCards(ctx context.Context, owner core.ID, board *core.ID, words []string, limit int) ([]FoundCard, error)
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
	Checklist(ctx context.Context, owner, id core.ID) (Checklist, error)
	InsertChecklist(ctx context.Context, c Checklist) error
	UpdateChecklist(ctx context.Context, c Checklist) error
	DeleteChecklist(ctx context.Context, id core.ID) error
	Items(ctx context.Context, card core.ID) ([]Item, error)
	Item(ctx context.Context, owner, id core.ID) (Item, error)
	InsertItem(ctx context.Context, i Item) error
	UpdateItem(ctx context.Context, i Item) error
	DeleteItem(ctx context.Context, id core.ID) error

	Comments(ctx context.Context, card core.ID) ([]Comment, error)
	Comment(ctx context.Context, owner, id core.ID) (Comment, error)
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
	PreviousDescription(ctx context.Context, owner, entry core.ID) (card core.ID, text string, err error)

	Archived(ctx context.Context, owner core.ID, kind string, before time.Time, limit int) ([]ArchivedItem, error)
}
