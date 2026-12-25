package cli

import (
	"context"
	"fmt"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

// found is one thing that a name can mean.
type found struct {
	id    core.ID
	code  string // for boards and cards
	name  string
	where string
	board core.ID // for lists and cards found by name
}

// asID reads an ID, or a link to a board or card. What is in the link can be a
// code, which works like an ID.
func asID(ref, page string) (core.ID, bool) {
	if u, err := url.Parse(ref); err == nil && u.Host != "" {
		_, ref, _ = strings.Cut(u.Path, "/"+page+"/")
		ref = strings.TrimSuffix(ref, "/")
		return core.ID(ref), ref != "" && !strings.Contains(ref, "/")
	}
	id, err := core.ParseID(ref)
	return id, err == nil
}

func called(ref string, all []found) (same []found) {
	ref = strings.TrimSpace(ref)
	for _, f := range all {
		if strings.EqualFold(strings.TrimSpace(f.name), ref) || f.code != "" && strings.EqualFold(f.code, ref) {
			same = append(same, f)
		}
	}
	return same
}

// pick chooses by name or code, and never guesses.
func pick(kind, ref string, all []found) (found, error) {
	same := called(ref, all)
	switch len(same) {
	case 1:
		return same[0], nil
	case 0:
		s := fmt.Sprintf("There is no %s called %q.", kind, ref)
		if len(all) > 0 && len(all) <= 20 {
			s += " There is:"
			for _, f := range all {
				s += "\n  " + f.String()
			}
		}
		return found{}, fail(exitNotFound, "%s", s)
	}
	s := fmt.Sprintf("More than one %s is called %q. Use the one you mean:", kind, ref)
	for _, f := range same {
		s += "\n  " + f.String()
	}
	return found{}, fail(exitNotFound, "%s", s)
}

func (f found) String() string {
	s := codeOr(f.code, f.id) + "  " + f.name
	if f.where != "" {
		s += " (" + f.where + ")"
	}
	return s
}

func (a *app) findBoard(ctx context.Context, ref string) (found, error) {
	if id, ok := asID(ref, "b"); ok {
		return found{id: id, name: ref}, nil
	}
	if ref == "" {
		return found{}, fail(exitUsage, "Say which board, with --board or BOARDIE_BOARD.")
	}
	all, err := call[[]boards.BoardSummary](ctx, a, "GET", "/boards", nil)
	if err != nil {
		return found{}, err
	}
	var out []found
	for _, b := range all.v {
		out = append(out, found{id: b.ID, code: b.Code, name: b.Name})
	}
	if len(called(ref, out)) == 0 && boardCode.MatchString(ref) {
		// A code it had before isn't in the list.
		if v, err := call[boards.BoardView](ctx, a, "GET", "/boards/"+ref, nil); err == nil {
			return found{id: v.v.Board.ID, name: v.v.Board.Name}, nil
		}
	}
	return pick("board", ref, out)
}

var (
	boardCode = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9]{1,9}$`)
	cardCode  = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9]{1,9}-[1-9][0-9]*$`)
)

// codeOr is the short code. An older server has none, and then it is the ID.
func codeOr(code string, id core.ID) string {
	if code != "" {
		return code
	}
	return string(id)
}

// views reads the chosen board, or every board when none is chosen.
func (a *app) views(ctx context.Context) ([]boards.BoardView, error) {
	var ids []core.ID
	if a.board != "" {
		b, err := a.findBoard(ctx, a.board)
		if err != nil {
			return nil, err
		}
		ids = append(ids, b.id)
	} else {
		all, err := call[[]boards.BoardSummary](ctx, a, "GET", "/boards", nil)
		if err != nil {
			return nil, err
		}
		for _, b := range all.v {
			ids = append(ids, b.ID)
		}
	}
	var out []boards.BoardView
	for _, id := range ids {
		v, err := call[boards.BoardView](ctx, a, "GET", "/boards/"+string(id), nil)
		if err != nil {
			return nil, err
		}
		out = append(out, v.v)
	}
	return out, nil
}

func (a *app) findList(ctx context.Context, ref string) (found, error) {
	if id, ok := asID(ref, "l"); ok {
		return found{id: id, name: ref}, nil
	}
	views, err := a.views(ctx)
	if err != nil {
		return found{}, err
	}
	var all []found
	for _, v := range views {
		for _, l := range v.Lists {
			all = append(all, found{l.ID, "", l.Name, "on " + v.Board.Name, v.Board.ID})
		}
	}
	return pick("list", ref, all)
}

func (a *app) findCard(ctx context.Context, ref string) (found, error) {
	if id, ok := asID(ref, "c"); ok {
		return found{id: id, name: ref}, nil
	}
	if cardCode.MatchString(ref) {
		// Otherwise it is a title that only looks like a code.
		if v, err := call[boards.CardView](ctx, a, "GET", "/cards/"+ref, nil); err == nil {
			return found{id: v.v.Card.ID, name: v.v.Card.Title, board: v.v.Card.BoardID}, nil
		}
	}
	views, err := a.views(ctx)
	if err != nil {
		return found{}, err
	}
	var all []found
	for _, v := range views {
		lists := map[core.ID]string{}
		for _, l := range v.Lists {
			lists[l.ID] = l.Name
		}
		for _, c := range v.Cards {
			all = append(all, found{c.ID, c.Code, c.Title, "in " + lists[c.ListID] + " on " + v.Board.Name, v.Board.ID})
		}
	}
	return pick("card", ref, all)
}

// findArchived looks in the archive, for what can be restored or deleted.
func (a *app) findArchived(ctx context.Context, kind, ref string) (found, error) {
	if id, ok := asID(ref, kind[:1]); ok {
		return found{id: id, name: ref}, nil
	}
	var all []found
	for before := (time.Time{}); ; {
		q := url.Values{"type": {kind}}
		if !before.IsZero() {
			q.Set("before", before.Format(time.RFC3339Nano))
		}
		page, err := call[[]boards.ArchivedItem](ctx, a, "GET", "/archive?"+q.Encode(), nil)
		if err != nil {
			return found{}, err
		}
		for _, i := range page.v {
			f := found{id: i.ID, code: i.Code, name: i.Name}
			if i.Type != "board" {
				f.where = "on " + i.BoardName
			}
			all = append(all, f)
			before = i.ArchivedAt
		}
		if len(page.v) < 50 {
			break
		}
	}
	return pick("archived "+kind, ref, all)
}

func count(n int, one string) string {
	if n == 1 {
		return "1 " + one
	}
	return fmt.Sprintf("%d %ss", n, one)
}
