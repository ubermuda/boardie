package boards

import (
	"context"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"

	"github.com/ubermuda/boardie/internal/core"
)

// Everything has an ID that never changes. Boards and cards also have a short
// code to read, type and share: HOME for a board, HOME-42 for a card on it.
// Whatever takes the ID of a board or card also takes its code, in capitals or
// not. board and card below are the only way in.

const maxCode = 10

var (
	boardCode = regexp.MustCompile(`^[A-Z][A-Z0-9]{1,9}$`)
	cardCode  = regexp.MustCompile(`^([A-Z][A-Z0-9]{1,9})-([1-9][0-9]{0,8})$`)
)

// IsBoardCode and IsCardCode tell what an address leads to: /b/HOME or /b/HOME-42.
// The code of a board has no hyphen, so nothing can be both.
func IsBoardCode(s string) bool { return boardCode.MatchString(strings.ToUpper(s)) }
func IsCardCode(s string) bool  { return cardCode.MatchString(strings.ToUpper(s)) }

func cleanCode(s string) (string, error) {
	s = strings.ToUpper(strings.TrimSpace(s))
	if !boardCode.MatchString(s) {
		return "", core.Invalid("The code needs 2 to %d letters and digits, and starts with a letter.", maxCode)
	}
	return s, nil
}

func (s *Service) boardID(ctx context.Context, owner, ref core.ID) (core.ID, error) {
	if id, err := core.ParseID(string(ref)); err == nil {
		return id, nil
	}
	code := strings.ToUpper(string(ref))
	if !IsBoardCode(code) {
		return "", core.Invalid("%q is not a valid ID or code.", ref)
	}
	return s.store.BoardByCode(ctx, owner, code)
}

func (s *Service) cardID(ctx context.Context, owner, ref core.ID) (core.ID, error) {
	if id, err := core.ParseID(string(ref)); err == nil {
		return id, nil
	}
	m := cardCode.FindStringSubmatch(strings.ToUpper(string(ref)))
	if m == nil {
		return "", core.Invalid("%q is not a valid ID or code.", ref)
	}
	n, _ := strconv.Atoi(m[2])
	return s.store.CardByCode(ctx, owner, m[1], n)
}

// board finds a board by its ID, its code, or a code it had before, and says what the
// actor may do there. When they aren't on it, it is as if there is none.
func (s *Service) board(ctx context.Context, a core.Actor, ref core.ID) (Board, core.Role, error) {
	id, err := s.boardID(ctx, a.OwnerID, ref)
	if err != nil {
		return Board{}, "", err
	}
	b, role, err := s.store.Board(ctx, a.PersonID, id)
	if a.ReadOnly {
		role = core.Read
	}
	return b, role, err
}

// card finds a card by its ID or code. The code of its board can be an earlier one.
func (s *Service) card(ctx context.Context, a core.Actor, ref core.ID) (Card, error) {
	id, err := s.cardID(ctx, a.OwnerID, ref)
	if err != nil {
		return Card{}, err
	}
	return s.store.Card(ctx, a.PersonID, id)
}

// BoardID returns the ID of the board that an ID or code stands for, and fails unless the
// actor can see it.
func (s *Service) BoardID(ctx context.Context, ref core.ID) (core.ID, error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return "", err
	}
	b, _, err := s.board(ctx, a, ref)
	return b.ID, err
}

// claim gives a board a code. One it had before is still its own.
func (w *write) claim(ctx context.Context, board core.ID, code string) error {
	has, err := w.s.store.ClaimCode(ctx, w.owner, board, code)
	if err != nil || has == board {
		return err
	}
	b, _, err := w.s.store.Board(ctx, w.actor.PersonID, has)
	if core.KindOf(err) == core.KindNotFound {
		// Its name is none of their business.
		return core.Conflict("The code %s is taken. Choose another one.", code)
	}
	if err != nil {
		return err
	}
	if b.Code == code {
		return core.Conflict("The board “%s” has the code %s. Choose another one.", short(b.Name), code)
	}
	return core.Conflict("%s was the code of the board “%s”, and still leads there. Choose another one.", code, short(b.Name))
}

// FreeCode suggests a code for a board that isn't among the ones in use.
func FreeCode(name string, used []string) string {
	code := codeFor(name)
	for i, c := 2, code; ; i++ {
		if !slices.Contains(used, c) {
			return c
		}
		n := strconv.Itoa(i)
		c = code[:min(len(code), maxCode-len(n))] + n
	}
}

// codeFor makes a code out of a name: the first letter of each word, or all of
// one short word. The web app suggests the same, in web/src/codes.ts.
func codeFor(name string) string {
	plain := strings.Map(func(r rune) rune {
		if unicode.Is(unicode.M, r) || r == '\'' || r == '’' {
			return -1
		}
		return unicode.ToUpper(r)
	}, norm.NFD.String(name))
	words := strings.FieldsFunc(plain, func(r rune) bool { return (r < 'A' || r > 'Z') && (r < '0' || r > '9') })
	for len(words) > 0 && words[0][0] <= '9' {
		words = words[1:]
	}
	code := ""
	switch {
	case len(words) == 1 && len(words[0]) <= 7:
		code = words[0]
	case len(words) == 1:
		code = words[0][:4]
	default:
		for _, w := range words[:min(len(words), 5)] {
			code += w[:1]
		}
	}
	if len(code) < 2 {
		return "BOARD"
	}
	return code
}
