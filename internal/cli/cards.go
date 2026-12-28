package cli

import (
	"context"
	"fmt"
	"io"
	"maps"
	"mime"
	"mime/multipart"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/spf13/cobra"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

func defaultBoard() string { return os.Getenv("BOARDIE_BOARD") }

// file is an attachment. The server's own type brings its image code along.
type file struct {
	ID   core.ID `json:"id"`
	Name string  `json:"name"`
	Size int64   `json:"size"`
	Type string  `json:"type"`
}

type cardView struct {
	boards.CardView
	Attachments []file `json:"attachments"`
}

func (a *app) cards() *cobra.Command {
	show := a.onBoard(command("show <card>", "Show everything on a card", "boardie card show \"Fix login\"", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		v, err := call[cardView](ctx, a, "GET", "/cards/"+string(c.id), nil)
		if err != nil || a.json {
			return a.sayIf(err, v)
		}
		b, err := call[boards.BoardView](ctx, a, "GET", "/boards/"+string(v.v.Card.BoardID), nil)
		if err != nil {
			return err
		}
		me, err := a.me(ctx)
		if err != nil {
			return err
		}
		a.showCard(v.v, b.v, me)
		return nil
	}))

	var list, description, forWho string
	var at place
	add := a.onBoard(command("add <title>", "Add a card", "boardie card add \"Fix login\" --list Doing\nboardie card add \"Fix login\" --list Doing --board Website --description - < notes.md", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		text, err := a.text(description)
		if err != nil {
			return err
		}
		body := some(obj{"title": args[0], "description": text, "assignee": forWho})
		l, err := a.findList(ctx, list)
		if err != nil {
			return err
		}
		a.stay(l)
		if err := at.add(ctx, body, a.findCard); err != nil {
			return err
		}
		c, err := call[boards.Card](ctx, a, "POST", "/lists/"+string(l.id)+"/cards", body)
		if err != nil {
			return err
		}
		code := c.v.Code
		return a.say(c, "Added card %s\n%s  %s/b/%s", c.v.Title, code, a.api.url, code)
	}))
	add.Flags().StringVarP(&list, "list", "l", "", "the list, by name or ID")
	add.Flags().StringVarP(&description, "description", "d", "", "Markdown, or - to read it from the input")
	add.Flags().StringVarP(&forWho, "assign", "a", "", "who gets it: somebody on the board, one of your agents or scripts, or me")
	add.MarkFlagRequired("list")
	at.flags(add, "card")

	find := a.onBoard(command("find <text>", "Find cards by words in their title, description, comments, or checklists", "boardie card find \"login safari\"", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		q := url.Values{"text": args}
		if a.board != "" {
			b, err := a.findBoard(ctx, a.board)
			if err != nil {
				return err
			}
			q.Set("board", string(b.id))
		}
		f, err := call[boards.Found](ctx, a, "GET", "/cards?"+q.Encode(), nil)
		if err != nil || a.json {
			return a.sayIf(err, f)
		}
		if len(f.v.Cards) == 0 {
			a.line("No card has that.")
			return nil
		}
		rows := [][]string{}
		for _, c := range f.v.Cards {
			rows = append(rows, []string{c.Code, c.Title, "in " + c.ListName + " on " + c.BoardName})
		}
		a.table(rows)
		if f.v.More {
			a.line("There are more. Use more words to find them.")
		}
		return nil
	}))

	var person bool
	mine := command("assigned", "Show the cards that are assigned to you, on all boards", "boardie card assigned\nboardie card assigned --person", cobra.NoArgs, func(ctx context.Context, _ []string) error {
		path := "/cards/assigned"
		if person {
			path += "?person=true"
		}
		v, err := call[boards.Assigned](ctx, a, "GET", path, nil)
		if err != nil || a.json {
			return a.sayIf(err, v)
		}
		me, err := a.me(ctx)
		if err != nil {
			return err
		}
		if len(v.v.Cards) == 0 {
			a.line("No card is waiting.")
		}
		for _, c := range v.v.Cards {
			a.line("%s  %s  in %s on %s", c.Code, c.Title, c.ListName, c.BoardName)
			if m := c.LastComment; m != nil {
				a.line("  %s, %s: %s", m.Author.To(me), when(m.CreatedAt), m.Text)
			}
		}
		if v.v.More {
			a.line("There are more, older than these.")
		}
		for _, d := range v.v.Done {
			a.line("and %d in %s on %s", d.Count, d.ListName, d.BoardName)
		}
		return nil
	})
	mine.Flags().BoolVar(&person, "person", false, "for an agent or script: the cards of whoever connected it")

	var title, newText, old, by, assignee string
	var edit *cobra.Command
	edit = a.onBoard(command("edit <card>", "Change a card's title, description, or assignee", "boardie card edit \"Fix login\" --title \"Fix login on Safari\"\nboardie card edit WEB-42 --assign Linda\nboardie card edit \"Fix login\" --replace \"on Safari\" --with \"on Safari 26\"", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		body := some(obj{"title": title})
		if edit.Flags().Changed("description") {
			text, err := a.text(newText)
			if err != nil {
				return err
			}
			body["description"] = text
		}
		if edit.Flags().Changed("assign") {
			body["assignee"] = assignee
		}
		if old != "" {
			body["replace"] = []boards.Replacement{{Old: old, New: by}}
		}
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		v, err := call[boards.Card](ctx, a, "PATCH", "/cards/"+string(c.id), body)
		if err != nil {
			return err
		}
		return a.say(v, "Changed card %s", v.v.Title)
	}))
	edit.Flags().StringVar(&title, "title", "", "the new title")
	edit.Flags().StringVarP(&newText, "description", "d", "", "Markdown that replaces the description, or - to read it from the input")
	edit.Flags().StringVar(&old, "replace", "", "exact text that is in the description once, to change only that")
	edit.Flags().StringVar(&by, "with", "", "what to put in place of --replace; empty takes it out")
	edit.Flags().StringVarP(&assignee, "assign", "a", "", "who gets it: somebody on the board, one of your agents or scripts, or me; empty is nobody")
	edit.MarkFlagsOneRequired("title", "description", "replace", "assign")
	edit.MarkFlagsMutuallyExclusive("description", "replace")
	edit.MarkFlagsRequiredTogether("replace", "with")

	var toList, saying string
	var to place
	move := a.onBoard(command("move <card>...", "Move cards to a list, or within their list; they go last without --first or --after", "boardie card move \"Fix login\" --list Done\nboardie card move WEB-42 WEB-43 --list Done --comment \"Released.\"", cobra.MinimumNArgs(1), func(ctx context.Context, args []string) error {
		if toList == "" && !to.first && to.after == "" {
			return fail(exitUsage, "Say where, with --list, --first or --after.")
		}
		text, err := a.text(saying)
		if err != nil {
			return err
		}
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		// The other names are looked up on the board of the card.
		v, err := call[cardView](ctx, a, "GET", "/cards/"+string(c.id), nil)
		if err != nil {
			return err
		}
		a.board = string(v.v.Card.BoardID)
		body := obj{"listId": v.v.Card.ListID}
		if toList != "" {
			l, err := a.findList(ctx, toList)
			if err != nil {
				return err
			}
			body["listId"] = l.id
		}
		if err := to.add(ctx, body, a.findCard); err != nil {
			return err
		}
		if len(args) > 1 || text != "" {
			return a.moveAll(ctx, c, args[1:], body, text)
		}
		m, err := call[boards.Card](ctx, a, "POST", "/cards/"+string(c.id)+"/move", body)
		if err != nil {
			return err
		}
		return a.say(m, "Moved card %s", m.v.Title)
	}))
	move.Flags().StringVarP(&toList, "list", "l", "", "the list, by name or ID")
	move.Flags().StringVarP(&saying, "comment", "c", "", "also add this comment to each card; Markdown, or - to read it from the input")
	to.flags(move, "card")

	var on string
	var long time.Duration
	var stop bool
	working := a.onBoard(command("working <card>", "Show for 5 minutes that you are working on a card, until you comment on it or change it", "boardie card working WEB-42\nboardie card working WEB-42 --for 20m\nboardie card working WEB-42 --stop", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		path := "/cards/" + string(c.id) + "/working"
		if stop {
			if err := do(ctx, a, "DELETE", path); err != nil {
				return err
			}
			return a.say(ok, "Nobody sees any more that you are working on %s", c.name)
		}
		body := obj{"on": on}
		if long != 0 {
			body["seconds"] = int(long.Seconds())
		}
		if _, err := call[struct{}](ctx, a, "POST", path, body); err != nil {
			return err
		}
		return a.say(ok, "Whoever has %s open sees that you are working on it", c.name)
	}))
	working.Flags().DurationVar(&long, "for", 0, "how long to show it, up to 30m")
	working.Flags().StringVar(&on, "on", core.OnThinking, "what you are doing: thinking, or writing a comment or the description")
	working.Flags().BoolVar(&stop, "stop", false, "stop showing it")
	working.MarkFlagsMutuallyExclusive("stop", "for")
	working.MarkFlagsMutuallyExclusive("stop", "on")

	all := a.archiving("card", "/cards/", a.findCard)
	a.onBoard(all[0])
	return group("card", "Show, find, add, move and change cards", append([]*cobra.Command{show, find, mine, add, edit, move, working}, all...)...)
}

// moveAll moves cards together, so that they stay in the order given, and either
// all of them move or none.
func (a *app) moveAll(ctx context.Context, first found, others []string, body obj, comment string) error {
	all := []found{first}
	for _, ref := range others {
		c, err := a.findCard(ctx, ref)
		if err != nil {
			return err
		}
		all = append(all, c)
	}
	var changes []obj
	for i, c := range all {
		ch := some(obj{"cardId": c.id, "listId": body["listId"], "comment": comment})
		if i == 0 {
			maps.Copy(ch, body)
		} else {
			ch["after"] = all[i-1].id
		}
		changes = append(changes, ch)
	}
	m, err := call[[]boards.ChangedCard](ctx, a, "PATCH", "/cards", obj{"cards": changes})
	if err != nil {
		return err
	}
	var names []string
	for _, c := range m.v {
		names = append(names, "Moved card "+c.Card.Title)
	}
	return a.say(m, "%s", strings.Join(names, "\n"))
}

func (a *app) showCard(v cardView, b boards.BoardView, me core.ID) {
	list := ""
	for _, l := range b.Lists {
		if l.ID == v.Card.ListID {
			list = l.Name + " on "
		}
	}
	code := v.Card.Code
	a.line("%s%s\n%s  %s/b/%s\nIn %s%s", v.Card.Title, archivedMark(v.Card.ArchivedAt != nil), code, a.api.url, code, list, b.Board.Name)
	if to := v.Card.Assignee; to != nil {
		a.line("Assigned to %s", to.To(me))
	}
	if v.Description != "" {
		a.line("\n%s", v.Description)
	}
	if len(v.Links) > 0 {
		a.line("\nLinks:")
	}
	for _, l := range v.Links {
		a.line("  %s  %s  %s", l.ID, l.Name, l.URL)
	}
	for _, c := range v.Checklists {
		a.line("\nChecklist: %s  %s", c.Name, c.ID)
		for _, i := range v.Items {
			if i.ChecklistID != c.ID {
				continue
			}
			mark := " "
			if i.Done {
				mark = "x"
			}
			a.line("  [%s] %s  %s", mark, i.ID, i.Text)
		}
	}
	if len(v.Comments) > 0 {
		a.line("\nComments:")
	}
	for _, c := range v.Comments {
		a.comment(c, me, "  ")
	}
	if len(v.Attachments) > 0 {
		a.line("\nFiles:")
	}
	for _, f := range v.Attachments {
		a.line("  %s  %s (%s, %s)", f.ID, f.Name, f.Type, size(f.Size))
	}
}

func when(t time.Time) string { return t.Local().Format("2006-01-02 15:04") }

func size(n int64) string {
	switch {
	case n >= 1<<20:
		return fmt.Sprintf("%.1f MB", float64(n)/(1<<20))
	case n >= 1<<10:
		return fmt.Sprintf("%d KB", n>>10)
	}
	return fmt.Sprintf("%d bytes", n)
}

func (a *app) checklists() *cobra.Command {
	var texts []string
	add := a.onBoard(command("add <card> <name>", "Add a checklist to a card", "boardie checklist add \"Fix login\" Steps --item Reproduce --item Fix", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		l, err := call[boards.Checklist](ctx, a, "POST", "/cards/"+string(c.id)+"/checklists", obj{"name": args[1]})
		if err != nil {
			return err
		}
		for _, t := range texts {
			if _, err := call[boards.Item](ctx, a, "POST", "/checklists/"+string(l.v.ID)+"/items", obj{"text": t}); err != nil {
				return fail(exitFailed, "The checklist %s was added, but not the item %q: %v", l.v.ID, t, err)
			}
		}
		return a.say(l, "Added checklist %s\n%s", l.v.Name, l.v.ID)
	}))
	add.Flags().StringArrayVar(&texts, "item", nil, "an item to start with; repeat for more")
	rename := command("rename <checklist-id> <name>", "Rename a checklist", "", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		return patch[boards.Checklist](ctx, a, "/checklists/", args[0], obj{"name": args[1]}, "Renamed the checklist")
	})
	return group("checklist", "Add, rename and delete the checklists on a card", add, rename, a.remove("checklist", "/checklists/"))
}

func (a *app) items() *cobra.Command {
	add := command("add <checklist-id> <text>", "Add an item to a checklist", "", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		id, err := ids(args[:1])
		if err != nil {
			return err
		}
		i, err := call[boards.Item](ctx, a, "POST", "/checklists/"+string(id[0])+"/items", obj{"text": args[1]})
		if err != nil {
			return err
		}
		return a.say(i, "Added item %s\n%s", i.v.Text, i.v.ID)
	})
	edit := command("edit <item-id> <text>", "Change the text of an item", "", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		return patch[boards.Item](ctx, a, "/items/", args[0], obj{"text": args[1]}, "Changed the item")
	})
	tick := func(use, short, said string, done bool) *cobra.Command {
		return command(use+" <item-id>", short, "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
			return patch[boards.Item](ctx, a, "/items/", args[0], obj{"done": done}, said)
		})
	}
	return group("item", "Add, tick, change and delete checklist items", add, edit,
		tick("check", "Tick an item", "Ticked the item", true), tick("uncheck", "Untick an item", "Unticked the item", false),
		a.remove("item", "/items/"))
}

func (a *app) links() *cobra.Command {
	var name string
	add := a.onBoard(command("add <card> <address>", "Add a link to a card, such as a pull request or a discussion with an agent", "boardie link add \"Fix login\" https://github.com/example/website/pull/12\nboardie link add WEB-42 codex://threads/0198c0de-0000-7000-8000-000000000000 --name \"Fixing the login\"", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		l, err := call[boards.Link](ctx, a, "POST", "/cards/"+string(c.id)+"/links", some(obj{"url": args[1], "name": name}))
		if err != nil {
			return err
		}
		return a.say(l, "Added link %s\n%s", l.v.Name, l.v.ID)
	}))
	add.Flags().StringVarP(&name, "name", "n", "", "what people read; without it, the title of the page")
	return group("link", "Add and delete the links on a card", add, a.remove("link", "/links/"))
}

func (a *app) comments() *cobra.Command {
	add := a.onBoard(command("add <card> <text>", "Comment on a card; the text is Markdown, or - to read it from the input", "boardie comment add \"Fix login\" \"It only happens on Safari.\"", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		text, err := a.text(args[1])
		if err != nil {
			return err
		}
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		v, err := call[boards.Comment](ctx, a, "POST", "/cards/"+string(c.id)+"/comments", obj{"text": text})
		if err != nil {
			return err
		}
		return a.say(v, "Added the comment\n%s", v.v.ID)
	}))
	edit := command("edit <comment-id> <text>", "Change a comment", "", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		text, err := a.text(args[1])
		if err != nil {
			return err
		}
		return patch[boards.Comment](ctx, a, "/comments/", args[0], obj{"text": text}, "Changed the comment")
	})
	return group("comment", "Add, change and delete comments on a card", add, edit, a.remove("comment", "/comments/"))
}

func patch[T any](ctx context.Context, a *app, path, ref string, body obj, said string) error {
	id, err := ids([]string{ref})
	if err != nil {
		return err
	}
	v, err := call[T](ctx, a, "PATCH", path+string(id[0]), body)
	if err != nil {
		return err
	}
	return a.say(v, "%s", said)
}

func (a *app) remove(kind, path string) *cobra.Command {
	return a.deletes(command("delete <"+kind+"-id>", "Delete a "+kind+" for good", "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		id, err := ids(args)
		if err != nil {
			return err
		}
		if err := a.sure("this " + kind); err != nil {
			return err
		}
		if err := do(ctx, a, "DELETE", path+string(id[0])); err != nil {
			return err
		}
		return a.say(ok, "Deleted the %s", kind)
	}))
}

func (a *app) history() *cobra.Command {
	var before string
	list := a.onBoard(command("list <card>", "Show what happened to a card, newest first, 50 at a time", "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		path := "/cards/" + string(c.id) + "/history"
		if before != "" {
			id, err := ids([]string{before})
			if err != nil {
				return err
			}
			path += "?before=" + string(id[0])
		}
		all, err := call[[]boards.HistoryEntry](ctx, a, "GET", path, nil)
		if err != nil || a.json {
			return a.sayIf(err, all)
		}
		me, err := a.me(ctx)
		if err != nil {
			return err
		}
		for _, h := range all.v {
			more := ""
			if h.HasPrevious {
				more = " (has the earlier description)"
			}
			a.line("%s  %s  %s %s%s", h.ID, when(h.At), h.Actor.To(me), h.Text, more)
		}
		return nil
	}))
	list.Flags().StringVar(&before, "before", "", "only what is older than this entry, by ID")
	show := command("show <entry-id>", "Show the description from before a change; the last 100 are kept", "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		id, err := ids(args)
		if err != nil {
			return err
		}
		d, err := call[boards.Description](ctx, a, "GET", "/history/"+string(id[0])+"/description", nil)
		if err != nil {
			return err
		}
		return a.say(d, "%s", d.v.Text)
	})
	restore := command("restore <entry-id>", "Bring back the description from before a change", "", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		id, err := ids(args)
		if err != nil {
			return err
		}
		c, err := call[boards.Card](ctx, a, "POST", "/history/"+string(id[0])+"/restore", nil)
		if err != nil {
			return err
		}
		return a.say(c, "Brought back the earlier description of %s", c.v.Title)
	})
	return group("history", "Show what happened to a card, and bring back earlier descriptions", list, show, restore)
}

func (a *app) files() *cobra.Command {
	add := a.onBoard(command("add <card> <path>", "Attach a file to a card", "boardie file add \"Fix login\" screenshot.png", cobra.ExactArgs(2), func(ctx context.Context, args []string) error {
		f, err := os.Open(args[1])
		if err != nil {
			return err
		}
		defer f.Close()
		c, err := a.findCard(ctx, args[0])
		if err != nil {
			return err
		}
		if _, err := a.connect(ctx); err != nil {
			return err
		}
		// Sent while it is read, so a large file doesn't fill the memory.
		r, w := io.Pipe()
		defer r.Close()
		form := multipart.NewWriter(w)
		go func() {
			part, err := form.CreateFormFile("file", filepath.Base(args[1]))
			if err == nil {
				_, err = io.Copy(part, f)
			}
			if err == nil {
				err = form.Close()
			}
			w.CloseWithError(err)
		}()
		res, err := a.api.send(ctx, "POST", "/api/v1/cards/"+string(c.id)+"/attachments", r, form.FormDataContentType())
		if err != nil {
			return err
		}
		v, err := read[file](a.api, res)
		if err != nil {
			return err
		}
		return a.say(v, "Attached %s\n%s", v.v.Name, v.v.ID)
	}))
	var to string
	get := command("get <file-id>", "Save an attached file here, under its own name", "boardie file get 0198c0de-0000-7000-8000-000000000000 --output copy.png", cobra.ExactArgs(1), func(ctx context.Context, args []string) error {
		id, err := ids(args)
		if err != nil {
			return err
		}
		c, err := a.connect(ctx)
		if err != nil {
			return err
		}
		res, err := c.send(ctx, "GET", "/api/v1/attachments/"+string(id[0])+"/file", nil, "")
		if err != nil {
			return err
		}
		defer res.Body.Close()
		if to == "-" {
			_, err := io.Copy(a.out, res.Body)
			return err
		}
		path := to
		if path == "" {
			_, p, _ := mime.ParseMediaType(res.Header.Get("Content-Disposition"))
			// The name was chosen by whoever attached it.
			path = clean(filepath.Base(strings.ReplaceAll(p["filename"], "\\", "/")))
			if path == "" || strings.HasPrefix(path, ".") || path == "/" {
				path = "file-" + string(id[0])
			}
		}
		out, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
		if os.IsExist(err) {
			return fail(exitFailed, "%s already exists. Choose another name with --output.", path)
		}
		if err != nil {
			return err
		}
		_, err = io.Copy(out, res.Body)
		if e := out.Close(); err == nil {
			err = e
		}
		if err != nil {
			os.Remove(path)
			return fail(exitFailed, "The file couldn't be saved: %v", err)
		}
		return a.say(obj{"path": path}, "Saved %s", path)
	})
	get.Flags().StringVarP(&to, "output", "o", "", "where to save it, or - to print it")
	return group("file", "Attach, save and delete files on a card", add, get, a.remove("file", "/attachments/"))
}
