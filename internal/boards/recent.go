package boards

import (
	"cmp"
	"slices"
	"time"
)

// Recent leaves out the older cards of a list that shows only its last ones. cards are
// those of that list, and stay in their order. The web app has the same rule in store.ts.
func (l List) Recent(cards []Card, now time.Time) []Card {
	if l.ShowLast == 0 {
		return cards
	}
	if l.ShowDays {
		from := now.AddDate(0, 0, -l.ShowLast)
		return only(cards, func(c Card) bool { return c.InListSince.After(from) })
	}
	if len(cards) <= l.ShowLast {
		return cards
	}
	latest := slices.SortedFunc(slices.Values(cards), later)
	last := latest[l.ShowLast-1]
	return only(cards, func(c Card) bool { return later(c, last) <= 0 })
}

// later sorts the card that came into its list last first.
func later(a, b Card) int {
	return cmp.Or(b.InListSince.Compare(a.InListSince), cmp.Compare(b.ID, a.ID))
}

func only(cards []Card, fits func(Card) bool) []Card {
	return slices.DeleteFunc(slices.Clone(cards), func(c Card) bool { return !fits(c) })
}
