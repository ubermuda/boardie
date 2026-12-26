package boards

import (
	"cmp"
	"context"
	"math"
	"slices"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

// Older says which cards of a list are left out, because it shows only its last ones.
type Older struct {
	ListID core.ID `json:"listId"`
	Count  int     `json:"count" doc:"How many"`
	From   string  `json:"from" doc:"Where they start. Pass it on to get them"`
}

type LatestCards struct {
	Seq   int64  `json:"seq" doc:"Last event included"`
	Cards []Card `json:"cards" doc:"The one that came into the list last is first"`
	Older *Older `json:"older,omitempty" doc:"What comes after these, unless that was all"`
}

// Latest says which cards of a list to read, starting with the one that came in last.
type Latest struct {
	After time.Time // only those that came in later than this
	From  time.Time // and at this time or before. ID decides between cards of the same time.
	ID    core.ID
	Limit int
}

const (
	// LatestPage is how many older cards can be read at once.
	LatestPage = 100
	lastID     = core.ID("ffffffff-ffff-ffff-ffff-ffffffffffff")
)

var never = time.Date(9999, 1, 1, 0, 0, 0, 0, time.UTC)

// recent returns the cards that a list shows, and what it leaves out.
func (s *Service) recent(ctx context.Context, l List) ([]Card, *Older, error) {
	q := Latest{From: never, ID: lastID, Limit: math.MaxInt32}
	if l.ShowLast > 0 && !l.ShowDays {
		return s.latest(ctx, l.ID, q, l.ShowLast)
	}
	if l.ShowLast > 0 {
		q.After = core.Now().AddDate(0, 0, -l.ShowLast)
	}
	cards, err := s.store.LatestCards(ctx, l.ID, q)
	if err != nil || l.ShowLast == 0 {
		return cards, nil, err
	}
	_, older, err := s.latest(ctx, l.ID, Latest{From: q.After, ID: lastID}, 0)
	return cards, older, err
}

// latest reads some cards of a list, and says what comes after them.
func (s *Service) latest(ctx context.Context, list core.ID, q Latest, some int) ([]Card, *Older, error) {
	q.Limit = some + 1
	cards, err := s.store.LatestCards(ctx, list, q)
	if err != nil || len(cards) <= some {
		return cards, nil, err
	}
	next := cards[some]
	n, err := s.store.CountCards(ctx, list, Latest{From: next.InListSince, ID: next.ID})
	return cards[:some], &Older{ListID: list, Count: n, From: next.InListSince.UTC().Format(time.RFC3339Nano) + "_" + string(next.ID)}, err
}

// LatestCards returns the cards of a list by when they came into it, one page at a time.
func (s *Service) LatestCards(ctx context.Context, id core.ID, from string) (v LatestCards, err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return v, err
	}
	q := Latest{From: never, ID: lastID}
	if from != "" {
		at, id, _ := strings.Cut(from, "_")
		if q.From, err = time.Parse(time.RFC3339Nano, at); err == nil {
			q.ID, err = core.ParseID(id)
		}
		if err != nil {
			return v, core.Invalid("Use from as it was in the answer before.")
		}
	}
	err = s.tx.InSnapshot(ctx, func(ctx context.Context) error {
		l, err := s.store.List(ctx, a.PersonID, id)
		if err != nil {
			return err
		}
		if l.ArchivedAt != nil {
			return core.Conflict("This list is archived. Restore it first.")
		}
		if v.Seq, err = s.journal.LastSeq(ctx, a.OwnerID); err != nil {
			return err
		}
		v.Cards, v.Older, err = s.latest(ctx, l.ID, q, LatestPage)
		return err
	})
	return v, err
}

func inOrder(a, b Card) int {
	return cmp.Or(strings.Compare(a.Position, b.Position), cmp.Compare(a.ID, b.ID))
}

// without leaves out what is on cards that aren't there.
func without[T any](all []T, cards []Card, card func(T) core.ID) []T {
	there := map[core.ID]bool{}
	for _, c := range cards {
		there[c.ID] = true
	}
	return slices.DeleteFunc(all, func(x T) bool { return !there[card(x)] })
}
