package cli

import (
	"cmp"
	"context"
	"fmt"
	"net/url"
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

// asID reads an ID, or a link to a board or card. A link has a code, which works
// like an ID, but only on the Boardie that it leads to.
func (a *app) asID(ctx context.Context, kind, ref string) (id core.ID, ok bool, err error) {
	u, err := url.Parse(ref)
	if err != nil || u.Host == "" {
		id, err := core.ParseID(ref)
		return id, err == nil, nil
	}
	_, code, _ := strings.Cut(u.Path, "/b/")
	code = strings.TrimSuffix(code, "/")
	if !(kind == "board" && boards.IsBoardCode(code) || kind == "card" && boards.IsCardCode(code)) {
		return "", false, nil
	}
	c, err := a.connect(ctx)
	if err != nil {
		return "", false, err
	}
	if here, err := url.Parse(c.url); err != nil || !sameHost(u, here) {
		return "", false, fail(exitUsage, "That link leads to %s, and this command works on %s. If both are the same Boardie, use the code %s instead of the link.", u.Host, c.url, strings.ToUpper(code))
	}
	return core.ID(code), true, nil
}

// sameHost compares two addresses. The same host with http and https is one Boardie.
func sameHost(a, b *url.URL) bool {
	port := func(u *url.URL) string {
		if p := u.Port(); p != map[string]string{"http": "80", "https": "443"}[u.Scheme] {
			return p
		}
		return ""
	}
	return strings.EqualFold(a.Hostname(), b.Hostname()) && port(a) == port(b)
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
	// A list has no code.
	s := cmp.Or(f.code, string(f.id)) + "  " + f.name
	if f.where != "" {
		s += " (" + f.where + ")"
	}
	return s
}

func (a *app) findBoard(ctx context.Context, ref string) (found, error) {
	if id, ok, err := a.asID(ctx, "board", ref); err != nil || ok {
		return found{id: id, name: ref}, err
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
	if len(called(ref, out)) == 0 && boards.IsBoardCode(ref) {
		// A code it had before isn't in the list.
		if v, err := call[boards.BoardView](ctx, a, "GET", "/boards/"+ref, nil); err == nil {
			return found{id: v.v.Board.ID, name: v.v.Board.Name}, nil
		}
	}
	return pick("board", ref, out)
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
	if id, ok, err := a.asID(ctx, "list", ref); err != nil || ok {
		return found{id: id, name: ref}, err
	}
	all, err := a.allLists(ctx)
	if err != nil {
		return found{}, err
	}
	return pick("list", ref, all)
}

// allLists reads the lists of the chosen board, or of every board.
func (a *app) allLists(ctx context.Context) ([]found, error) {
	views, err := a.views(ctx)
	if err != nil {
		return nil, err
	}
	var all []found
	for _, v := range views {
		for _, l := range v.Lists {
			all = append(all, found{l.ID, "", l.Name, "on " + v.Board.Name, v.Board.ID})
		}
	}
	return all, nil
}

func (a *app) findCard(ctx context.Context, ref string) (found, error) {
	if id, ok, err := a.asID(ctx, "card", ref); err != nil || ok {
		return found{id: id, name: ref}, err
	}
	if boards.IsCardCode(ref) {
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
	if id, ok, err := a.asID(ctx, kind, ref); err != nil || ok {
		return found{id: id, name: ref}, err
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
