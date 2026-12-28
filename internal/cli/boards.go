package cli

import (
	"cmp"
	"context"
	"fmt"
	"net/url"
	"strconv"
	"strings"
	"text/tabwriter"

	"github.com/spf13/cobra"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

func (a *app) onBoard(c *cobra.Command) *cobra.Command {
	c.Flags().StringVarP(&a.board, "board", "b", "", "the board, by code, name, ID or link (default: BOARDIE_BOARD, or look on all)")
	pre := c.RunE
	c.RunE = func(c *cobra.Command, args []string) error {
		if a.board == "" {
			a.board = defaultBoard()
		}
		return pre(c, args)
	}
	return c
}

// place says where something goes.
type place struct {
	first bool
	after string
}

func (p *place) flags(c *cobra.Command, what string) {
	c.Flags().BoolVar(&p.first, "first", false, "put it first")
	c.Flags().StringVar(&p.after, "after", "", "put it right after this "+what)
	c.MarkFlagsMutuallyExclusive("first", "after")
}

func (p place) add(ctx context.Context, body obj, find func(context.Context, string) (found, error)) error {
	if p.first {
		body["first"] = true
	}
	if p.after != "" {
		f, err := find(ctx, p.after)
		if err != nil {
			return err
		}
		body["after"] = f.id
	}
	return nil
}

// stay looks up the names that follow on the same board.
func (a *app) stay(f found) {
	if f.board != "" {
		a.board = string(f.board)
	}
}

func (a *app) table(rows [][]string) {
	var b strings.Builder
	w := tabwriter.NewWriter(&b, 0, 0, 2, ' ', 0)
	for _, r := range rows {
		for i := range r {
			r[i] = strings.NewReplacer("\t", " ", "\n", " ").Replace(r[i])
		}
		fmt.Fprintln(w, strings.Join(r, "\t"))
	}
	w.Flush()
	a.line("%s", strings.TrimRight(b.String(), "\n"))
}

func (a *app) boards() *cobra.Command {
	list := command("list", "List your boards", "", cobra.NoArgs, func(ctx context.Context, _ []string) error {
		all, err := call[[]boards.BoardSummary](ctx, a, "GET", "/boards", nil)
		if err != nil || a.json {
			return a.sayIf(err, all)
		}
		if len(all.v) == 0 {
			a.line("There are no boards yet.")
			return nil
		}
		rows := [][]string{}
		for _, b := range all.v {
			n := 0
			for _, c := range b.CardsPerList {
				n += c
			}
			rows = append(rows, []string{b.Code, b.Name, count(n, "card"), sharing(b.Role, b.People)})
		}
		a.table(rows)
		return nil
	})
	var only, with []string
	show := command("show [board]", "Show a board, with its lists and cards", "boardie board show Website\nboardie board show Website --list \"To do\" --with descriptions,comments", cobra.MaximumNArgs(1), func(ctx context.Context, args []string) error {
		ref := defaultBoard()
		if len(args) > 0 {
			ref = args[0]
		}
		b, err := a.findBoard(ctx, ref)
		if err != nil {
			return err
		}
		q := url.Values{"list": only, "include": {strings.Join(with, ",")}, "recent": {strconv.FormatBool(!a.json)}}
		v, err := call[boards.BoardView](ctx, a, "GET", "/boards/"+string(b.id)+"?"+q.Encode(), nil)
		if err != nil || a.json {
			return a.sayIf(err, v)
		}
		me, err := a.me(ctx)
		if err != nil {
			return err
		}
		a.showBoard(v.v, me)
		return nil
	})
	show.Flags().StringArrayVarP(&only, "list", "l", nil, "only this list, by name or ID; repeat for more")
	show.Flags().StringSliceVar(&with, "with", nil, "also what is on the cards: descriptions, comments, or both with a comma in between")

	var color, code string
	var lists []string
	add := command("add <name>", "Add a board", `boardie board add Website --code WEB --list "To do" --list Doing --list Done`, cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		body := obj{"name": args[0]}
		if color != "" {
			body["color"] = color
		}
		if code != "" {
			body["code"] = code
		}
		if len(lists) > 0 {
			body["lists"] = lists
		}
		b, err := call[boards.Board](ctx, a, "POST", "/boards", body)
		if err != nil {
			return err
		}
		c := b.v.Code
		return a.say(b, "Added board %s\n%s  %s/b/%s", b.v.Name, c, a.api.url, c)
	})
	add.Flags().StringVar(&code, "code", "", "short code for its cards: HOME gives HOME-1, HOME-2 (default: made from the name)")
	add.Flags().StringVar(&color, "color", "", "blue, plum, forest, coral, yellow, teal, lime, or rose")
	add.Flags().StringArrayVar(&lists, "list", nil, "name of a list to start with; repeat for more")

	var name, newCode, newColor string
	edit := command("edit <board>", "Change a board's name, code or color", "boardie board edit Website --name \"New website\"", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		b, err := a.findBoard(ctx, args[0])
		if err != nil {
			return err
		}
		v, err := call[boards.Board](ctx, a, "PATCH", "/boards/"+string(b.id), some(obj{"name": name, "code": newCode, "color": newColor}))
		if err != nil {
			return err
		}
		c := v.v.Code
		return a.say(v, "Changed board %s\n%s  %s/b/%s", v.v.Name, c, a.api.url, c)
	})
	edit.Flags().StringVar(&name, "name", "", "the new name")
	edit.Flags().StringVar(&newCode, "code", "", "the new code; links with the old one keep working")
	edit.Flags().StringVar(&newColor, "color", "", "blue, plum, forest, coral, yellow, teal, lime, or rose")
	edit.MarkFlagsOneRequired("name", "code", "color")

	return group("board", "List, show, add and change boards", append([]*cobra.Command{list, show, add, edit}, a.archiving("board", "/boards/", a.findBoard)...)...)
}

// sharing says who else is on a board, and what you can do there. It is empty for one of
// your own.
func sharing(role core.Role, people []boards.Member) string {
	var parts []string
	if len(people) > 1 {
		names := make([]string, len(people))
		for i, p := range people {
			names[i] = p.Name
		}
		parts = append(parts, "shared: "+strings.Join(names, ", "))
	}
	if role == core.Read {
		parts = append(parts, "read-only")
	}
	return strings.Join(parts, ", ")
}

func (a *app) showBoard(v boards.BoardView, me core.ID) {
	code := v.Board.Code
	a.line("%s%s\n%s  %s/b/%s", v.Board.Name, archivedMark(v.Board.ArchivedAt != nil), code, a.api.url, code)
	if s := sharing(v.Role, v.People); s != "" {
		a.line("%s%s", strings.ToUpper(s[:1]), s[1:])
	}
	for _, l := range v.Lists {
		var cards []boards.Card
		for _, c := range v.Cards {
			if c.ListID == l.ID {
				cards = append(cards, c)
			}
		}
		older := 0
		for _, o := range v.Older {
			if o.ListID == l.ID {
				older = o.Count
			}
		}
		n := count(len(cards)+older, "card")
		if l.CardLimit > 0 {
			n += fmt.Sprintf(", limit %d", l.CardLimit)
		}
		if l.Done {
			n += ", done"
		}
		a.line("\n%s (%s)  %s", l.Name, n, l.ID)
		for _, c := range cards {
			a.line("  %s  %s%s", c.Code, c.Title, extras(c, me))
			for _, d := range v.Descriptions {
				if d.CardID == c.ID {
					a.line("    %s", strings.ReplaceAll(d.Text, "\n", "\n    "))
				}
			}
			for _, m := range v.Comments {
				if m.CardID == c.ID {
					a.comment(m, me, "    ")
				}
			}
		}
		if older > 0 {
			a.line("  and %s, see them with --list %q", count(older, "older card"), l.Name)
		}
	}
}

func (a *app) comment(m boards.Comment, me core.ID, indent string) {
	a.line("%s%s  %s, %s\n%s  %s", indent, m.ID, m.Author.To(me), when(m.CreatedAt), indent, strings.ReplaceAll(m.Text, "\n", "\n  "+indent))
}

func extras(c boards.Card, me core.ID) string {
	var s []string
	if c.Assignee != nil {
		s = append(s, c.Assignee.To(me))
	}
	if c.ItemsTotal > 0 {
		s = append(s, fmt.Sprintf("%d/%d done", c.ItemsDone, c.ItemsTotal))
	}
	if c.Comments > 0 {
		s = append(s, count(c.Comments, "comment"))
	}
	if c.Attachments > 0 {
		s = append(s, count(c.Attachments, "file"))
	}
	if len(s) == 0 {
		return ""
	}
	return " [" + strings.Join(s, ", ") + "]"
}

func archivedMark(yes bool) string {
	if yes {
		return " (archived)"
	}
	return ""
}

func (a *app) lists() *cobra.Command {
	var color, limit, last string
	var isDone bool
	var at place
	add := a.onBoard(command("add <name>", "Add a list to a board", "boardie list add Review --board Website --after Doing", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		b, err := a.findBoard(ctx, a.board)
		if err != nil {
			return err
		}
		body := obj{"name": args[0]}
		if err := listFlags(body, color, limit, last); err != nil {
			return err
		}
		if isDone {
			body["done"] = true
		}
		if err := at.add(ctx, body, a.findList); err != nil {
			return err
		}
		l, err := call[boards.List](ctx, a, "POST", "/boards/"+string(b.id)+"/lists", body)
		if err != nil {
			return err
		}
		return a.say(l, "Added list %s\n%s", l.v.Name, l.v.ID)
	}))
	add.Flags().StringVar(&color, "color", "", "sky, lime, amber, rose, lilac or none")
	add.Flags().StringVar(&limit, "limit", "", "how many cards it should hold at most")
	add.Flags().StringVar(&last, "show-last", "", showLast)
	add.Flags().BoolVar(&isDone, "done", false, doneCards)
	at.flags(add, "list")

	var name, newColor, newLimit, newLast string
	var newDone bool
	var edit *cobra.Command
	edit = a.onBoard(command("edit <list>", "Change a list's name, color, card limit, how many cards show, or whether they are done", "boardie list edit Doing --limit 3\nboardie list edit Done --show-last 7d\nboardie list edit Shipped --done", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		body := some(obj{"name": name})
		if err := listFlags(body, newColor, newLimit, newLast); err != nil {
			return err
		}
		if edit.Flags().Changed("done") {
			body["done"] = newDone
		}
		l, err := a.findList(ctx, args[0])
		if err != nil {
			return err
		}
		v, err := call[boards.List](ctx, a, "PATCH", "/lists/"+string(l.id), body)
		if err != nil {
			return err
		}
		return a.say(v, "Changed list %s", v.v.Name)
	}))
	edit.Flags().StringVar(&name, "name", "", "the new name")
	edit.Flags().StringVar(&newColor, "color", "", "sky, lime, amber, rose, lilac or none")
	edit.Flags().StringVar(&newLimit, "limit", "", "how many cards it should hold at most; 0 for no limit")
	edit.Flags().StringVar(&newLast, "show-last", "", showLast)
	edit.Flags().BoolVar(&newDone, "done", false, doneCards+"; --done=false for not")
	edit.MarkFlagsOneRequired("name", "color", "limit", "show-last", "done")

	var to place
	move := a.onBoard(command("move <list>", "Move a list on its board; without a flag it goes last", "boardie list move Review --after Doing", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		l, err := a.findList(ctx, args[0])
		if err != nil {
			return err
		}
		a.stay(l)
		body := obj{}
		if err := to.add(ctx, body, a.findList); err != nil {
			return err
		}
		v, err := call[boards.List](ctx, a, "POST", "/lists/"+string(l.id)+"/move", body)
		if err != nil {
			return err
		}
		return a.say(v, "Moved list %s", v.v.Name)
	}))
	to.flags(move, "list")
	all := a.archiving("list", "/lists/", a.findList)
	a.onBoard(all[0])
	return group("list", "Add, move and change the lists on a board", append([]*cobra.Command{add, edit, move}, all...)...)
}

const showLast = "show only the last cards, such as 20, or 7d for those of the last 7 days; 0 for all"
const doneCards = "the cards in it are done, so nobody still has to do them"

func listFlags(body obj, color, limit, last string) error {
	if color != "" {
		body["color"] = color
	}
	if limit != "" {
		n, err := strconv.Atoi(limit)
		if err != nil || n < 0 {
			return fail(exitUsage, "--limit takes a number, such as 3, or 0 for no limit.")
		}
		body["cardLimit"] = n
	}
	if last != "" {
		number, days := strings.CutSuffix(last, "d")
		n, err := strconv.Atoi(number)
		if err != nil || n < 0 {
			return fail(exitUsage, "--show-last takes a number of cards, such as 20, or of days, such as 7d, or 0 for all.")
		}
		body["showLast"], body["showDays"] = n, days
	}
	return nil
}

// some leaves out what was not given.
func some(all obj) obj {
	for k, v := range all {
		if v == "" {
			delete(all, k)
		}
	}
	return all
}

// archiving makes the three commands that boards, lists and cards share.
func (a *app) archiving(kind, path string, find func(context.Context, string) (found, error)) []*cobra.Command {
	use := " <" + kind + ">"
	archive := command("archive"+use, "Put a "+kind+" in the archive", "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		f, err := find(ctx, args[0])
		if err == nil {
			err = do(ctx, a, "POST", path+string(f.id)+"/archive")
		}
		if err != nil {
			return err
		}
		return a.say(ok, "Archived %s %s", kind, f.name)
	})
	restore := command("restore"+use, "Bring a "+kind+" back from the archive", "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		f, err := a.findArchived(ctx, kind, args[0])
		if err == nil {
			err = do(ctx, a, "POST", path+string(f.id)+"/restore")
		}
		if err != nil {
			return err
		}
		return a.say(ok, "Restored %s %s", kind, f.name)
	})
	del := a.deletes(command("delete"+use, "Delete an archived "+kind+" for good", "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		f, err := a.findArchived(ctx, kind, args[0])
		if err != nil {
			return err
		}
		what := kind + " " + f.name
		switch kind {
		case "board":
			what += ", with everything on it,"
		case "list":
			what += ", with its cards, also those that were archived earlier,"
		}
		if err := a.sure(what); err != nil {
			return err
		}
		if err := do(ctx, a, "DELETE", path+string(f.id)); err != nil {
			return err
		}
		return a.say(ok, "Deleted %s %s", kind, f.name)
	}))
	return []*cobra.Command{archive, restore, del}
}

func (a *app) archive() *cobra.Command {
	var kind string
	c := command("archive", "List what is in the archive, latest first", "boardie archive --type card", cobra.NoArgs, func(ctx context.Context, _ []string) error {
		path := "/archive"
		if kind != "" {
			path += "?type=" + kind
		}
		all, err := call[[]boards.ArchivedItem](ctx, a, "GET", path, nil)
		if err != nil || a.json {
			return a.sayIf(err, all)
		}
		if len(all.v) == 0 {
			a.line("The archive is empty.")
			return nil
		}
		rows := [][]string{}
		for _, i := range all.v {
			where := ""
			if i.Type != "board" {
				where = "on " + i.BoardName
			}
			// A list has no code.
			rows = append(rows, []string{cmp.Or(i.Code, string(i.ID)), i.Type, i.Name, where, i.ArchivedAt.Local().Format("2006-01-02 15:04")})
		}
		a.table(rows)
		return nil
	})
	c.Flags().StringVar(&kind, "type", "", "card, list or board")
	return c
}

// sayIf prints the answer for programs, unless there was an error.
func (a *app) sayIf(err error, v any) error {
	if err != nil {
		return err
	}
	return a.print(v)
}

func ids(args []string) ([]core.ID, error) {
	var out []core.ID
	for _, v := range args {
		id, err := core.ParseID(v)
		if err != nil {
			return nil, fail(exitUsage, "%q isn't an ID. \"boardie card show\" prints the IDs.", v)
		}
		out = append(out, id)
	}
	return out, nil
}
