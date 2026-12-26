package boards

import (
	"slices"
	"strings"
	"unicode/utf8"

	"roci.dev/fracdex"

	"github.com/ubermuda/boardie/internal/core"
)

const (
	maxName        = 200
	maxTitle       = 500
	maxItem        = 1000
	maxComment     = 50_000
	maxDescription = 200_000
	maxCardLimit   = 9999

	// KeptDescriptions is how many earlier descriptions a card keeps, see PDR-020.
	KeptDescriptions = 100
)

// line cleans up text that must be a single, non-empty line.
func line(what, s string, max int) (string, error) {
	s = strings.Join(strings.Fields(s), " ")
	if s == "" {
		return "", core.Invalid("%s can’t be empty.", what)
	}
	return s, length(what, s, max)
}

func length(what, s string, max int) error {
	if utf8.RuneCountInString(s) > max {
		return core.Invalid("%s can’t be longer than %d characters.", what, max)
	}
	if strings.ContainsRune(s, 0) || !utf8.ValidString(s) {
		return core.Invalid("%s contains characters that can’t be saved.", what)
	}
	return nil
}

func oneOf(what, s string, allowed []string) error {
	if !slices.Contains(allowed, s) {
		return core.Invalid("%s must be one of: %s.", what, strings.Join(allowed, ", "))
	}
	return nil
}

// between returns a position that sorts after a and before b. Either may be
// empty, for the start and the end.
func between(a, b string) (string, error) { return fracdex.KeyBetween(a, b) }

// Placement says where something goes among its siblings. The zero value means
// last.
type Placement struct {
	After *core.ID // goes right after this sibling
	First bool
}

func (p Placement) check() error {
	if p.After != nil && p.First {
		return core.Invalid("Say after or first, not both.")
	}
	return nil
}

// place returns the position for a list placed among its siblings, which are
// sorted and don't include the list itself.
func place(siblings []List, p Placement) (string, error) {
	if err := p.check(); err != nil {
		return "", err
	}
	i := len(siblings)
	if p.After != nil {
		i = slices.IndexFunc(siblings, func(l List) bool { return l.ID == p.After.Clean() }) + 1
		if i == 0 {
			return "", core.Invalid("The list to place it after isn’t on this board.")
		}
	} else if p.First {
		i = 0
	}
	var a, b string
	if i > 0 {
		a = siblings[i-1].Position
	}
	if i < len(siblings) {
		b = siblings[i].Position
	}
	return between(a, b)
}
