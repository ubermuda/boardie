package cli

import (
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
	name  string
	where string
	board core.ID // for lists and cards found by name
}

// asID reads an ID, or a link to a board or card.
func asID(ref, page string) (core.ID, bool) {
	if u, err := url.Parse(ref); err == nil && u.Host != "" {
		_, ref, _ = strings.Cut(u.Path, "/"+page+"/")
	}
	id, err := core.ParseID(ref)
	return id, err == nil
}

// pick chooses by name, and never guesses.
func pick(kind, ref string, all []found) (found, error) {
	var same []found
	for _, f := range all {
		if strings.EqualFold(strings.TrimSpace(f.name), strings.TrimSpace(ref)) {
			same = append(same, f)
		}
	}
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
	s := fmt.Sprintf("More than one %s is called %q. Use the ID:", kind, ref)
	for _, f := range same {
		s += "\n  " + f.String()
	}
	return found{}, fail(exitNotFound, "%s", s)
}

func (f found) String() string {
	s := fmt.Sprintf("%s  %s", f.id, f.name)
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
		out = append(out, found{id: b.ID, name: b.Name})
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
			all = append(all, found{l.ID, l.Name, "on " + v.Board.Name, v.Board.ID})
		}
	}
	return pick("list", ref, all)
}

func (a *app) findCard(ctx context.Context, ref string) (found, error) {
	if id, ok := asID(ref, "c"); ok {
		return found{id: id, name: ref}, nil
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
			all = append(all, found{c.ID, c.Title, "in " + lists[c.ListID] + " on " + v.Board.Name, v.Board.ID})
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
			f := found{id: i.ID, name: i.Name}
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
