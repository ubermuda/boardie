package cli

import (
	"bufio"
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/spf13/cobra"

	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/core"
)

const (
	// silence is how long the server can say nothing before the connection
	// counts as lost. It sends something every 15 seconds.
	silence  = 45 * time.Second
	maxPause = 30 * time.Second // between two tries to connect
	// catchUp is how long to wait for the next change that was missed. The server
	// sends those right after each other.
	catchUp = time.Second
)

// watchable are the words for --only, and the start of the event types they mean.
var watchable = map[string][]string{
	"boards": {"board"}, "lists": {"list"}, "cards": {"card"}, "checklists": {"checklist", "item"},
	"links": {"link"}, "comments": {"comment"}, "files": {"attachment"},
}

// watchTypes are the event types that --only takes as they are.
var watchTypes = []string{
	"board.created", "board.updated", "board.archived", "board.restored", "board.deleted",
	"list.created", "list.updated", "list.moved", "list.archived", "list.restored", "list.deleted",
	"card.created", "card.updated", "card.moved", "card.assigned", "card.archived", "card.restored", "card.deleted",
	"checklist.created", "checklist.updated", "checklist.deleted", "item.created", "item.updated", "item.deleted", "link.created", "link.deleted",
	"comment.created", "comment.updated", "comment.deleted", "attachment.created", "attachment.deleted",
}

const watchWords = "boards, lists, cards, links, checklists, comments, files, or a type such as comment.created"

const watchLong = `Show what changes on a board, or on all boards, as it happens. It keeps running,
and connects again by itself when the connection is lost.

--into shows a card that is added to a list, moved there from another one, or
restored there. --out-of shows a card that is moved to another list or archived.
A list that is archived or restored with its cards doesn't count. --only, --into,
and --out-of add up: a change is shown when one of them fits. --by applies to all.

--quiet waits until nothing happened for that many seconds, then shows everything
as one result. More changes to the same cards make it wait longer. A card that was
moved away and back, or only passed through a list, is left out of --into and
--out-of, so use it to skip moves that somebody corrects right away. It also waits
while a person is still writing on one of those cards. 10 seconds is often enough for
comments, and 15 for the rest.

Every change has a number, which comes first on its line, and is "seq" with
--json. Give the last one you saw to --since to continue after it. Without
--since, only new changes are shown. The "seq" in the answer of
"boardie board show --json" is a place to start from, too.

--remember keeps that number in a file instead, so the same command continues
where it stopped. The first time, it starts with new changes. To start somewhere
else, write a number in the file. Use another file for each thing you watch. The
number is saved when a change is shown. To get a change again when you were stopped
before you dealt with it, use --since, and keep the number yourself.

Changes are kept for 7 days. When some that you haven't seen are gone, a line of
the type "reset" says so. Look at the board again, and continue from its number.
It is shown whatever the filters say, and --once stops after it.

--json prints one JSON object per line: the event, as the API sends it. With
--quiet it is {"type":"changes","seq":812,"events":[...]}, with those in "events".

Exit codes are those of "boardie --help": 3 when the board or a list is gone, and
4 when you have to sign in.`

// watch is one run of the command.
type watch struct {
	a       *app
	ref     string // the board as it was given
	board   core.ID
	found   bool
	me      core.ID            // whose sign-in this is
	names   map[core.ID]string // of all boards, when none was given
	types   []string
	into    followed
	outOf   followed
	by      string
	once    bool
	quiet   time.Duration
	after   int64 // the last event seen, or -1
	file    string
	saved   int64 // what is in the file, or -1
	started bool
	lost    bool // whether it said that the connection is lost

	// Of the connection there is now.
	received bool  // whether the server said anything
	before   int64 // the last event from before it was made

	// Only with quiet.
	held   []holding
	due    time.Time // when what is held is shown, unless something happens
	trails map[core.ID]*trail
	// writing are the people who are busy on a card right now, by card and person.
	writing map[[2]core.ID]bool
}

// followed are lists, as they were given and then by ID.
type followed struct {
	refs []string
	ids  []core.ID
}

func (f followed) has(id core.ID) bool { return id != "" && slices.Contains(f.ids, id) }

// holding is a change that waits until it is quiet.
type holding struct {
	event core.Event
	data  json.RawMessage
	match match
	trail *trail
}

// trail is where a card has been, from its first move until it stayed for a while.
// An empty list means that it wasn't on the board.
type trail struct {
	from, to core.ID
	at       time.Time
}

// match is why a change is shown.
type match struct {
	only        bool
	into, outOf core.ID
}

func (m match) any() bool { return m != match{} }

// errDone ends the command because it did what it had to.
var errDone = errors.New("done")

func (a *app) watch() *cobra.Command {
	w := &watch{a: a, after: -1, saved: -1, trails: map[core.ID]*trail{}}
	var only []string
	var quiet int
	var c *cobra.Command
	c = command("watch [board]", "Show changes as they happen",
		`boardie watch Website
boardie watch Website --only comments --by people --json
boardie watch Website --only comment.created --by people --once --json --since 812
boardie watch Website --into "To do" --out-of Blocked --quiet 15 --once --json --remember website.seq`,
		cobra.MaximumNArgs(1), func(ctx context.Context, args []string) error {
			for _, o := range only {
				if types, ok := watchable[o]; ok {
					w.types = append(w.types, types...)
				} else if slices.Contains(watchTypes, o) {
					w.types = append(w.types, o)
				} else {
					return fail(exitUsage, "--only takes %s, not %q.", watchWords, o)
				}
			}
			if w.by != "" && w.by != "people" && w.by != "agents" {
				return fail(exitUsage, "--by takes people or agents, not %q.", w.by)
			}
			if c.Flags().Changed("since") && w.after < 0 {
				return fail(exitUsage, "--since takes the number of a change, such as 812.")
			}
			if quiet < 0 || c.Flags().Changed("quiet") && quiet == 0 {
				return fail(exitUsage, "--quiet takes a number of seconds, such as 15.")
			}
			w.quiet = time.Duration(quiet) * time.Second
			if c.Flags().Changed("remember") {
				if err := w.recall(); err != nil {
					return err
				}
			}
			if w.ref = defaultBoard(); len(args) > 0 {
				w.ref = args[0]
			}
			return w.run(ctx)
		})
	c.Long = watchLong
	c.Flags().StringSliceVar(&only, "only", nil, "only changes to these, separated by commas: "+watchWords)
	c.Flags().StringArrayVar(&w.into.refs, "into", nil, "cards that come into this list; can be repeated")
	c.Flags().StringArrayVar(&w.outOf.refs, "out-of", nil, "cards that leave this list; can be repeated")
	c.Flags().StringVar(&w.by, "by", "", "only changes made by people, or by agents (which includes scripts)")
	c.Flags().IntVar(&quiet, "quiet", 0, "wait until it was quiet for this many seconds, then show everything as one result")
	c.Flags().BoolVar(&w.once, "once", false, "stop after the first change, or the first result with --quiet")
	c.Flags().Int64Var(&w.after, "since", -1, "start with what happened after the change with this number")
	c.Flags().Lookup("since").DefValue = "0" // keeps -1 out of the help
	c.Flags().StringVar(&w.file, "remember", "", "keep the number of the last change in this file, and continue from it")
	c.MarkFlagsMutuallyExclusive("since", "remember")
	return c
}

// recall reads the number that an earlier run kept.
func (w *watch) recall() error {
	if w.file == "" {
		return fail(exitUsage, "--remember takes the name of a file.")
	}
	b, err := os.ReadFile(w.file)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	n, err := strconv.ParseInt(strings.TrimSpace(string(b)), 10, 64)
	if err != nil || n < 0 {
		return fail(exitUsage, "%s has something else in it than the number of a change. Use another file.", w.file)
	}
	w.after, w.saved = n, n
	return nil
}

// remember keeps the last event for the next run. What is held was not shown yet,
// so that has to come again.
func (w *watch) remember() error {
	if w.file == "" || w.after == w.saved || len(w.held) > 0 {
		return nil
	}
	if err := replace(w.file, fmt.Appendln(nil, w.after)); err != nil {
		return err
	}
	w.saved = w.after
	return nil
}

// run follows the changes until there is a reason to stop. Whatever may pass,
// such as a server that restarts, is no reason.
func (w *watch) run(ctx context.Context) error {
	pause := time.Second
	for {
		w.received = false
		err := w.follow(ctx)
		var f *failure
		switch {
		case ctx.Err() != nil:
			return ctx.Err()
		case errors.Is(err, errDone):
			return nil
		case err != nil && !(errors.As(err, &f) && f.code == exitFailed):
			// It can't go on, but what is held did happen.
			if e := w.release(); errors.Is(e, errDone) {
				return nil
			}
			return err
		case err != nil && !w.lost:
			w.lost = true
			fmt.Fprintln(w.a.err, clean(err.Error())+"\nTrying again until it works.")
		}
		if w.received {
			pause = time.Second
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(pause):
		}
		pause = min(2*pause, maxPause)
	}
}

// follow connects once and shows changes until the connection ends.
func (w *watch) follow(ctx context.Context) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	// The sign-in may have to be renewed since the last time.
	w.a.api = nil
	c, err := w.a.connect(ctx)
	if err != nil {
		return err
	}
	defer c.http.CloseIdleConnections()
	if err := w.find(ctx); err != nil {
		return err
	}
	q := url.Values{}
	if w.board != "" {
		q.Set("board", string(w.board))
	}
	if w.after >= 0 {
		q.Set("after", fmt.Sprint(w.after))
	}
	res, err := c.send(ctx, http.MethodGet, "/api/v1/events?"+q.Encode(), nil, "")
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if !strings.HasPrefix(res.Header.Get("Content-Type"), "text/event-stream") {
		return fail(exitFailed, "%s didn't answer like Boardie does. Check the address.", c.url)
	}
	w.before, w.writing = -1, map[[2]core.ID]bool{}
	// A connection can also die without a word, for example when the computer sleeps.
	quiet := time.AfterFunc(silence, cancel)
	defer quiet.Stop()
	type message struct {
		event string
		data  []byte
	}
	messages := make(chan message)
	go func() {
		defer close(messages) // the next try finds out what is wrong
		lines := bufio.NewReader(res.Body)
		var m message
		for {
			line, err := lines.ReadBytes('\n')
			if err != nil {
				return
			}
			quiet.Reset(silence)
			switch name, value, _ := bytes.Cut(bytes.TrimRight(line, "\r\n"), []byte(": ")); string(name) {
			case "event":
				m.event = string(value)
			case "data":
				m.data = value
			case "":
				select {
				case messages <- m:
				case <-ctx.Done():
					return
				}
				m = message{}
			}
		}
	}()
	for {
		var due <-chan time.Time
		// Not before the server said what was missed.
		if len(w.held) > 0 && w.before >= 0 && !w.unfinished() {
			due = time.After(time.Until(w.due))
		}
		select {
		case m, ok := <-messages:
			if !ok {
				return nil
			}
			if err := w.handle(m.event, m.data); err != nil {
				return err
			}
		case <-due:
			if err := w.release(); err != nil {
				return err
			}
		}
	}
}

// find looks up the board and the lists, once, or the names of all boards.
func (w *watch) find(ctx context.Context) error {
	if w.ref != "" && w.board == "" {
		f, err := w.a.findBoard(ctx, w.ref)
		if err != nil {
			return err
		}
		w.board = f.id
	}
	if w.ref == "" {
		all, err := call[[]boards.BoardSummary](ctx, w.a, "GET", "/boards", nil)
		if err != nil {
			return err
		}
		w.names = map[core.ID]string{}
		for _, b := range all.v {
			w.names[b.ID] = b.Name
		}
	}
	if w.me == "" {
		var err error
		if w.me, err = w.a.me(ctx); err != nil {
			return err
		}
	}
	if w.found || len(w.into.refs)+len(w.outOf.refs) == 0 {
		return nil
	}
	w.a.board = string(w.board)
	all, err := w.a.allLists(ctx)
	if err != nil {
		return err
	}
	for _, f := range []*followed{&w.into, &w.outOf} {
		f.ids = nil
		for _, ref := range f.refs {
			// Also an ID is looked up: a list that isn't there would be waited for
			// without end.
			id := core.ID(ref).Clean()
			if !slices.ContainsFunc(all, func(l found) bool { return l.id == id }) {
				l, err := pick("list", ref, all)
				if err != nil {
					return err
				}
				id = l.id
			}
			f.ids = append(f.ids, id)
		}
	}
	w.found = true
	return nil
}

func (w *watch) handle(event string, data []byte) error {
	var e core.Event
	if event == "" {
		return nil
	}
	if err := json.Unmarshal(data, &e); err != nil {
		return fail(exitFailed, "%s sent something that can't be read: %v", w.a.api.url, err)
	}
	w.received = true
	switch event {
	case "working":
		var s core.Sign
		if err := json.Unmarshal(data, &s); err != nil {
			return err
		}
		if by := [2]core.ID{s.CardID, s.Who.Key()}; s.On == "" {
			delete(w.writing, by)
		} else if !s.Who.Automated {
			w.writing[by] = true
		}
	case "ping":
		if w.after < 0 {
			w.after = e.Seq
		}
		if !w.started {
			w.started = true
			fmt.Fprintf(w.a.err, "Watching for changes after %d. Stop with Ctrl+C.\n", w.after)
		} else if w.lost {
			fmt.Fprintln(w.a.err, "Connected again.")
		}
		w.lost = false
		if w.before < 0 {
			w.before = e.Seq
			w.wait(catchUp)
		}
		return w.remember()
	case "reset":
		// What was held comes first, with the number from before the gap.
		if err := w.release(); err != nil {
			return err
		}
		w.after = e.Seq
		var err error
		if w.a.json {
			err = w.object(obj{"type": "reset", "seq": e.Seq})
		} else {
			_, err = fmt.Fprintf(w.a.out, "%d  Some changes before this one are no longer kept. Look at the board again.\n", e.Seq)
		}
		return w.shown(err)
	case "change":
		w.after = e.Seq
		for _, c := range e.Changes {
			var b boards.Board
			if c.Kind == "board" && w.names != nil && json.Unmarshal(c.Value, &b) == nil {
				w.names[c.ID] = b.Name
			}
		}
		if m := w.match(e); w.quiet > 0 {
			w.hold(e, data, m)
		} else if m.any() {
			if err := w.shown(w.line(e, data)); err != nil {
				return err
			}
		}
		gone := ""
		if w.board != "" && e.Type == "board.deleted" {
			gone = "The board was deleted."
		} else if w.board != "" && e.Type == "board.removed" {
			gone = "The board isn’t shared with you any more."
		} else if e.Type == "list.deleted" && (w.into.has(e.ListID) || w.outOf.has(e.ListID)) {
			gone = "A list that you follow was deleted."
		}
		if gone != "" {
			if err := w.release(); err != nil {
				return err
			}
			return fail(exitNotFound, "%s", gone)
		}
	}
	return nil
}

func (w *watch) object(v any) error {
	b, err := json.Marshal(v)
	if err == nil {
		_, err = fmt.Fprintf(w.a.out, "%s\n", b)
	}
	return err
}

func (w *watch) line(e core.Event, data []byte) error {
	line := string(data)
	if !w.a.json {
		line = clean(strings.ReplaceAll(w.tell(e), "\n", " "))
	}
	_, err := fmt.Fprintln(w.a.out, line)
	return err
}

// shown is called after each result. When nobody can read them, it stops.
func (w *watch) shown(err error) error {
	if err == nil {
		err = w.remember()
	}
	if err == nil && w.once {
		return errDone
	}
	return err
}

// counts says whether a change is by somebody that --by asks for.
func (w *watch) counts(e core.Event) bool {
	return e.BoardID != "" && // not about a board, such as a new version of the app
		e.Seen == nil && // sent to those who are let in like a browser
		(w.by == "" || e.Actor.Automated == (w.by == "agents"))
}

func (w *watch) match(e core.Event) (m match) {
	if !w.counts(e) {
		return m
	}
	kind, _, _ := strings.Cut(e.Type, ".")
	m.only = len(w.types)+len(w.into.ids)+len(w.outOf.ids) == 0 ||
		slices.Contains(w.types, kind) || slices.Contains(w.types, e.Type)
	from, to, _ := moved(e)
	if w.into.has(to) {
		m.into = to
	}
	if w.outOf.has(from) {
		m.outOf = from
	}
	return m
}

// moved returns which list a card left and which one it came into. Either is
// empty when the card was, or is, not on the board.
func moved(e core.Event) (from, to core.ID, ok bool) {
	switch e.Type {
	case "card.created", "card.restored":
		return "", e.ListID, true
	case "card.archived":
		return e.ListID, "", true
	case "card.moved":
		if e.From != nil {
			return e.From.ID, e.ListID, true
		}
	}
	return "", "", false
}

// hold keeps a change until it has been quiet.
func (w *watch) hold(e core.Event, data []byte, m match) {
	from, to, ok := moved(e)
	if ok {
		// Moves by anyone count here: what matters is where the card is in the end.
		t := w.trails[e.CardID]
		if t == nil || e.At.Sub(t.at) > w.quiet {
			t = &trail{from: from}
			w.trails[e.CardID] = t
		}
		t.to, t.at = to, e.At
	}
	// Also a move the other way, which may be about to be undone.
	more := m.any() || w.counts(e) && (w.into.has(from) || w.outOf.has(to) ||
		e.CardID != "" && slices.ContainsFunc(w.held, func(h holding) bool { return h.event.CardID == e.CardID }))
	if m.any() {
		w.held = append(w.held, holding{e, data, m, w.trails[e.CardID]})
	}
	switch {
	case e.Seq > w.before:
		if more {
			w.wait(w.quiet)
		}
	case more:
		// It happened a while ago, so some of the quiet may have passed already.
		w.wait(max(catchUp, min(w.quiet, w.quiet-time.Since(e.At))))
	default:
		w.wait(catchUp)
	}
}

// unfinished says whether somebody is still writing on a card with changes that wait. The
// server says when they stop, also when they only went away.
func (w *watch) unfinished() bool {
	if w.by == "agents" {
		return false
	}
	return slices.ContainsFunc(w.held, func(h holding) bool {
		for by := range w.writing {
			if by[0] == h.event.CardID {
				return true
			}
		}
		return false
	})
}

// wait puts off showing what is held for at least this long.
func (w *watch) wait(d time.Duration) {
	if at := time.Now().Add(d); at.After(w.due) {
		w.due = at
	}
}

// release shows what was held, as one result.
func (w *watch) release() error {
	held := w.settled()
	w.held, w.due = nil, time.Time{}
	clear(w.trails)
	if len(held) == 0 {
		return nil
	}
	if !w.a.json {
		for _, h := range held {
			if err := w.line(h.event, h.data); err != nil {
				return err
			}
		}
		return w.shown(nil)
	}
	events := make([]json.RawMessage, len(held))
	for i, h := range held {
		events[i] = h.data
	}
	return w.shown(w.object(obj{"type": "changes", "seq": w.after, "events": events}))
}

// settled leaves out the moves that came to nothing: a card that isn't in the list
// any more, or that was there before. Of a card that came or left more than once, one
// move is enough.
func (w *watch) settled() []holding {
	type once struct{ card, list core.ID }
	keep := make([]bool, len(w.held))
	came, left := map[once]bool{}, map[once]bool{}
	for i := len(w.held) - 1; i >= 0; i-- { // the last time it came
		h := w.held[i]
		at := once{h.event.CardID, h.match.into}
		if at.list != "" && !came[at] && h.trail.from != at.list && w.trails[at.card].to == at.list {
			keep[i], came[at] = true, true
		}
	}
	for i, h := range w.held { // the first time it left
		at := once{h.event.CardID, h.match.outOf}
		if at.list != "" && !left[at] && h.trail.from == at.list && w.trails[at.card].to != at.list {
			keep[i], left[at] = true, true
		}
	}
	var out []holding
	for i, h := range w.held {
		if keep[i] || h.match.only {
			out = append(out, h)
		}
	}
	return out
}

// tell is an event as a line for people.
func (w *watch) tell(e core.Event) string {
	did := strings.Join(e.Did, ", ")
	if did == "" {
		// Not worth a mention in the card's history, but it did happen.
		kind, verb, _ := strings.Cut(e.Type, ".")
		did = verb + " this " + kind
	}
	if e.From != nil {
		did += ", from " + e.From.Name
	}
	if e.Excerpt != "" {
		did += ": " + e.Excerpt
	}
	about := w.names[e.BoardID]
	if e.CardID != "" {
		about = e.Code + " " + e.Title
	}
	s := fmt.Sprintf("%d  %s  ", e.Seq, when(e.At))
	if about != "" {
		s += about + "  "
	}
	return s + cmp.Or(e.Actor.To(w.me), "Someone") + " " + did
}
