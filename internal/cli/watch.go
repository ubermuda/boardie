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
	"slices"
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
)

// watchable are the words for --only, and the start of the event types they mean.
var watchable = map[string][]string{
	"boards": {"board"}, "lists": {"list"}, "cards": {"card"}, "checklists": {"checklist", "item"},
	"comments": {"comment"}, "files": {"attachment"},
}

const watchWords = "boards, lists, cards, checklists, comments, files"

const watchLong = `Show what changes on a board, or on all boards, as it happens. It keeps running,
and connects again by itself when the connection is lost.

Every change has a number, which comes first on its line, and is "seq" with
--json. Give the last one you saw to --since to continue after it. Without
--since, only new changes are shown. The "seq" in the answer of
"boardie board show --json" is a place to start from, too.

Changes are kept for 7 days. When some of those after --since are gone, a line of
the type "reset" says so. Look at the board again, and continue from its number.
It is shown whatever --only and --by say, and --once stops after it.

--json prints one JSON object per line: the event, as the API sends it.`

// watch is one run of the command.
type watch struct {
	a        *app
	ref      string // the board as it was given
	board    core.ID
	names    map[core.ID]string // of all boards, when none was given
	types    []string
	by       string
	once     bool
	after    int64 // the last event seen, or -1
	started  bool
	lost     bool // whether it said that the connection is lost
	received bool // whether the server said anything since the last try
}

// errDone ends the command because it did what it had to.
var errDone = errors.New("done")

func (a *app) watch() *cobra.Command {
	w := &watch{a: a, after: -1}
	var only []string
	var c *cobra.Command
	c = command("watch [board]", "Show changes as they happen",
		"boardie watch Website\nboardie watch Website --only comments --by people --json\nboardie watch Website --only comments --by people --once --json --since 812",
		cobra.MaximumNArgs(1), func(ctx context.Context, args []string) error {
			for _, o := range only {
				types, ok := watchable[o]
				if !ok {
					return fail(exitUsage, "--only takes %s, not %q.", watchWords, o)
				}
				w.types = append(w.types, types...)
			}
			if w.by != "" && w.by != "people" && w.by != "agents" {
				return fail(exitUsage, "--by takes people or agents, not %q.", w.by)
			}
			if c.Flags().Changed("since") && w.after < 0 {
				return fail(exitUsage, "--since takes the number of a change, such as 812.")
			}
			if w.ref = defaultBoard(); len(args) > 0 {
				w.ref = args[0]
			}
			return w.run(ctx)
		})
	c.Long = watchLong
	c.Flags().StringSliceVar(&only, "only", nil, "only changes to these, separated by commas: "+watchWords)
	c.Flags().StringVar(&w.by, "by", "", "only changes made by people, or by agents (which includes scripts)")
	c.Flags().BoolVar(&w.once, "once", false, "stop after the first change that is shown")
	c.Flags().Int64Var(&w.after, "since", -1, "start with what happened after the change with this number")
	c.Flags().Lookup("since").DefValue = "0" // keeps -1 out of the help
	return c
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
	// A connection can also die without a word, for example when the computer sleeps.
	quiet := time.AfterFunc(silence, cancel)
	defer quiet.Stop()
	lines := bufio.NewReader(res.Body)
	var event string
	var data []byte
	for {
		line, err := lines.ReadBytes('\n')
		if err != nil {
			return nil // the next try finds out what is wrong
		}
		quiet.Reset(silence)
		switch name, value, _ := bytes.Cut(bytes.TrimRight(line, "\r\n"), []byte(": ")); string(name) {
		case "event":
			event = string(value)
		case "data":
			data = value
		case "":
			if err := w.handle(event, data); err != nil {
				return err
			}
			event, data = "", nil
		}
	}
}

// find looks up the board, once, or the names of all boards.
func (w *watch) find(ctx context.Context) error {
	if w.ref != "" {
		if w.board != "" {
			return nil
		}
		f, err := w.a.findBoard(ctx, w.ref)
		w.board = f.id
		return err
	}
	all, err := call[[]boards.BoardSummary](ctx, w.a, "GET", "/boards", nil)
	if err != nil {
		return err
	}
	w.names = map[core.ID]string{}
	for _, b := range all.v {
		w.names[b.ID] = b.Name
	}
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
		return nil
	case "reset":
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
		if w.wants(e) {
			line := string(data)
			if !w.a.json {
				line = clean(strings.ReplaceAll(w.tell(e), "\n", " "))
			}
			_, err := fmt.Fprintln(w.a.out, line)
			if err = w.shown(err); err != nil {
				return err
			}
		}
		if w.board != "" && e.Type == "board.deleted" {
			return fail(exitNotFound, "The board was deleted.")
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

// shown is called after each line. When nobody can read them, it stops.
func (w *watch) shown(err error) error {
	if err == nil && w.once {
		return errDone
	}
	return err
}

func (w *watch) wants(e core.Event) bool {
	kind, _, _ := strings.Cut(e.Type, ".")
	return e.BoardID != "" && // not about a board, such as a new version of the app
		(len(w.types) == 0 || slices.Contains(w.types, kind)) &&
		(w.by == "" || e.Actor.Automated == (w.by == "agents"))
}

// tell is an event as a line for people.
func (w *watch) tell(e core.Event) string {
	did := strings.Join(e.Did, ", ")
	if did == "" {
		// Not worth a mention in the card's history, but it did happen.
		kind, verb, _ := strings.Cut(e.Type, ".")
		did = verb + " this " + kind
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
	return s + cmp.Or(e.Actor.Name, "Someone") + " " + did
}
