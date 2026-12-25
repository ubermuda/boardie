package app_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/cli"
	"github.com/ubermuda/boardie/internal/config"
)

// watching runs boardie watch until the test ends.
type watching struct {
	t         *testing.T
	out, errs safe
	done      chan int
}

func watch(t *testing.T, args ...string) *watching {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	w := &watching{t: t, done: make(chan int, 1)}
	go func() {
		w.done <- cli.Run(ctx, "test", append([]string{"watch"}, args...), strings.NewReader(""), &w.out, &w.errs)
	}()
	t.Cleanup(cancel)
	return w
}

func (w *watching) until(b *safe, want string) {
	w.t.Helper()
	for range 200 {
		if strings.Contains(b.String(), want) {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	w.t.Fatalf("%q never came. Output:\n%s\nErrors:\n%s", want, w.out.String(), w.errs.String())
}

func (w *watching) ends(code int) string {
	w.t.Helper()
	select {
	case got := <-w.done:
		if got != code {
			w.t.Fatalf("ended with %d instead of %d: %s", got, code, w.errs.String())
		}
	case <-time.After(10 * time.Second):
		w.t.Fatalf("didn't end. Output:\n%s\nErrors:\n%s", w.out.String(), w.errs.String())
	}
	return w.out.String()
}

func TestWatch(t *testing.T) {
	in := start(t)
	you := in.setUp()
	script, scriptID := in.agent(you, "Script")
	cliHome(t)

	// Something between the two that can go down, as when a server is updated.
	var down atomic.Bool
	at, _ := url.Parse(in.url)
	proxy := httputil.NewSingleHostReverseProxy(at)
	proxy.FlushInterval = -1
	front := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if down.Load() {
			http.Error(w, "Bad gateway", http.StatusBadGateway)
			return
		}
		proxy.ServeHTTP(w, r)
	}))
	t.Cleanup(front.Close) // after the watchers, which hold on to it
	t.Setenv("BOARDIE_URL", front.URL)
	t.Setenv("BOARDIE_KEY", script.key)

	worked(t, "", "board", "add", "Website", "--code", "WEB", "--list", "Doing")
	worked(t, "", "board", "add", "House", "--code", "HOUSE", "--list", "Paint")
	card := made(t, "card", "add", "Fix login", "-l", "Doing")
	other := made(t, "card", "add", "Hallway", "-l", "Paint")
	say := func(card, text string) {
		t.Helper()
		you.ok("POST", "/api/v1/cards/"+card+"/comments", obj{"text": text}, nil)
	}

	refused(t, 2, "--only takes", "watch", "WEB", "--only", "comment")
	refused(t, 2, "--by takes", "watch", "WEB", "--by", "me")
	refused(t, 2, "--since takes", "watch", "WEB", "--since", "-5")
	refused(t, 3, "no board called", "watch", "Nope")

	all := watch(t)
	web := watch(t, "web", "--only", "comments,files", "--by", "people", "--json")
	agents := watch(t, "WEB", "--by", "agents")
	for _, w := range []*watching{all, web, agents} {
		w.until(&w.errs, "Watching for changes after ")
	}
	worked(t, "", "comment", "add", card, "By a script")
	say(other, "Which color?")
	say(card, "One \x1b[31m**red**")
	worked(t, "", "list", "add", "Done", "-b", "WEB")
	all.until(&all.out, "WEB-1 Fix login  Owner commented: One [31mred\n")
	all.until(&all.out, "HOUSE-1 Hallway  Owner commented: Which color?\n")
	all.until(&all.out, "Website  Script added the list")
	agents.until(&agents.out, "Script added the list")
	if s := agents.out.String(); !strings.Contains(s, "Script commented: By a script") || strings.Contains(s, "Owner") {
		t.Error(s)
	}

	// While it is down, it keeps trying, and then shows what it missed.
	down.Store(true)
	say(card, "While away")
	front.CloseClientConnections()
	web.until(&web.errs, "Trying again until it works.")
	down.Store(false)
	web.until(&web.errs, "Connected again.")
	web.until(&web.out, "While away")
	lines := strings.Split(strings.TrimSpace(web.out.String()), "\n")
	if len(lines) != 2 {
		t.Fatalf("%q", lines)
	}
	var first struct {
		Seq     int64
		Type    string
		Excerpt string
	}
	if err := json.Unmarshal([]byte(lines[0]), &first); err != nil || first.Type != "comment.created" {
		t.Fatal(first, err)
	}

	// What --once prints is where the next one starts.
	since := func(seq int64) []string {
		return []string{"WEB", "--only", "comments", "--by", "people", "--once", "--json", "--since", strconv.FormatInt(seq, 10)}
	}
	if s := watch(t, since(first.Seq-1)...).ends(0); s != lines[0]+"\n" {
		t.Error(s)
	}
	if s := watch(t, since(first.Seq)...).ends(0); s != lines[1]+"\n" {
		t.Error(s)
	}
	// Numbers that the server can't continue from are told, also past the filters.
	if s := watch(t, since(999999)...).ends(0); !strings.HasPrefix(s, `{"seq":`) || !strings.HasSuffix(s, `"type":"reset"}`+"\n") {
		t.Error(s)
	}

	house := watch(t, "HOUSE", "--by", "people")
	house.until(&house.errs, "Watching for changes after ")
	worked(t, "", "board", "archive", "HOUSE")
	worked(t, "", "board", "delete", "HOUSE", "--yes")
	if s := house.ends(3); s != "" || !strings.Contains(house.errs.String(), "was deleted") {
		t.Error(s, house.errs.String())
	}

	you.ok("DELETE", "/api/v1/agents/"+scriptID, nil, nil)
	web.ends(4)
}

type result struct {
	Seq    int64
	Type   string
	Code   string
	From   *struct{ ID, Name string }
	Events []result
}

func (w *watching) result() (r result) {
	w.t.Helper()
	if err := json.Unmarshal([]byte(w.ends(0)), &r); err != nil {
		w.t.Fatal(err)
	}
	return r
}

// told are the events of a result, as "type code".
func (r result) told() string {
	var s []string
	for _, e := range r.Events {
		s = append(s, e.Type+" "+e.Code)
	}
	return strings.Join(s, ", ")
}

// flow is a board to move cards on, by the owner and by a script.
type flow struct {
	in          *install
	you, script *client
	lists       map[string]string
	t           *testing.T
}

func newFlow(t *testing.T) *flow {
	in := start(t)
	you := in.setUp()
	script, _ := in.agent(you, "Script")
	cliHome(t)
	t.Setenv("BOARDIE_URL", in.url)
	t.Setenv("BOARDIE_KEY", script.key)
	worked(t, "", "board", "add", "Website", "--code", "WEB", "--list", "Ideas", "--list", "To do", "--list", "Doing", "--list", "Waiting")
	var v struct{ Lists []struct{ ID, Name string } }
	you.ok("GET", "/api/v1/boards/WEB", nil, &v)
	f := &flow{in, you, script, map[string]string{}, t}
	for _, l := range v.Lists {
		f.lists[l.Name] = l.ID
	}
	return f
}

func (f *flow) seq() string {
	var v struct{ Seq int64 }
	f.you.ok("GET", "/api/v1/boards/WEB", nil, &v)
	return strconv.FormatInt(v.Seq, 10)
}

func (f *flow) add(list, title string) {
	f.you.ok("POST", "/api/v1/lists/"+f.lists[list]+"/cards", obj{"title": title}, nil)
}

func (f *flow) move(c *client, card, list string) {
	f.t.Helper()
	c.ok("POST", "/api/v1/cards/"+card+"/move", obj{"listId": f.lists[list]}, nil)
}

func TestWatchLists(t *testing.T) {
	f := newFlow(t)
	f.add("Ideas", "One")
	f.add("Waiting", "Two")

	refused(t, 3, "no list called", "watch", "WEB", "--into", "Nope")
	refused(t, 3, "no list called", "watch", "WEB", "--into", "01890a5d-ac96-774b-bcce-b302099a8057")
	refused(t, 2, "--only takes", "watch", "WEB", "--only", "comment.made")
	refused(t, 2, "--quiet takes", "watch", "WEB", "--quiet", "0")

	lists := watch(t, "WEB", "--into", "to do", "--out-of", f.lists["Waiting"], "--only", "comment.created", "--json")
	people := watch(t, "--into", "To do", "--by", "people")
	for _, w := range []*watching{lists, people} {
		w.until(&w.errs, "Watching for changes after ")
	}
	f.move(f.you, "WEB-1", "Doing")
	f.move(f.you, "WEB-1", "To do")
	f.move(f.you, "WEB-1", "To do") // only another place
	f.move(f.script, "WEB-2", "To do")
	f.move(f.you, "WEB-2", "Waiting")
	f.you.ok("POST", "/api/v1/cards/WEB-2/archive", nil, nil)
	f.add("To do", "Three")
	var c struct{ ID string }
	f.you.ok("POST", "/api/v1/cards/WEB-3/comments", obj{"text": "Hello"}, &c)
	f.you.ok("PATCH", "/api/v1/comments/"+c.ID, obj{"text": "Hello again"}, nil)
	f.add("To do", "Four")
	lists.until(&lists.out, "WEB-4")
	people.until(&people.out, "WEB-4")

	var got []string
	for _, l := range strings.Split(strings.TrimSpace(lists.out.String()), "\n") {
		var e result
		if err := json.Unmarshal([]byte(l), &e); err != nil {
			t.Fatal(err)
		}
		s := e.Type + " " + e.Code
		if e.From != nil {
			s += " from " + e.From.Name
		}
		got = append(got, s)
	}
	want := "card.moved WEB-1 from Doing, card.moved WEB-2 from Waiting, card.archived WEB-2, card.created WEB-3, comment.created WEB-3, card.created WEB-4"
	if s := strings.Join(got, ", "); s != want {
		t.Errorf("got  %s\nwant %s", s, want)
	}
	if s := people.out.String(); !strings.Contains(s, "WEB-1 One  Owner moved this card to To do, from Doing\n") || strings.Contains(s, "WEB-2") {
		t.Error(s)
	}

	f.you.ok("POST", "/api/v1/lists/"+f.lists["To do"]+"/archive", nil, nil)
	f.you.ok("DELETE", "/api/v1/lists/"+f.lists["To do"], nil, nil)
	lists.ends(3)
}

func TestWatchQuiet(t *testing.T) {
	f := newFlow(t)
	f.add("Ideas", "One")
	f.add("Ideas", "Two")
	f.add("Waiting", "Three")
	f.add("To do", "Four")
	args := func(more ...string) []string {
		return append([]string{"WEB", "--into", "To do", "--out-of", "Waiting", "--only", "comment.created", "--by", "people", "--once", "--json", "--quiet", "2"}, more...)
	}

	w := watch(t, args()...)
	w.until(&w.errs, "Watching for changes after ")
	f.move(f.you, "WEB-4", "Doing") // away and straight back
	f.move(f.you, "WEB-4", "To do")
	f.move(f.you, "WEB-3", "Doing") // the same, for the list it left
	f.move(f.you, "WEB-3", "Waiting")
	f.move(f.you, "WEB-1", "To do")
	f.move(f.you, "WEB-2", "To do") // only passes through
	f.move(f.script, "WEB-2", "Doing")
	time.Sleep(1200 * time.Millisecond)
	f.you.ok("PATCH", "/api/v1/cards/WEB-1", obj{"description": "Still writing"}, nil)
	time.Sleep(1200 * time.Millisecond)
	if s := w.out.String(); s != "" {
		t.Fatal("it didn't wait:", s)
	}
	f.you.ok("POST", "/api/v1/cards/WEB-1/comments", obj{"text": "Done"}, nil)
	r := w.result()
	if r.Type != "changes" || r.told() != "card.moved WEB-1, comment.created WEB-1" || r.Seq != r.Events[1].Seq {
		t.Errorf("%+v", r)
	}

	// What was missed comes as one result too, without waiting much longer.
	since := strconv.FormatInt(r.Seq, 10)
	f.move(f.you, "WEB-3", "Doing")
	f.add("To do", "Five")
	time.Sleep(2500 * time.Millisecond)
	f.add("To do", "Six")
	f.move(f.script, "WEB-6", "Doing")
	if r = watch(t, args("--since", since)...).result(); r.told() != "card.moved WEB-3, card.created WEB-5" {
		t.Errorf("%+v", r)
	}

	// Moved away for good, then back some time later: that is a new move.
	since = f.seq()
	f.move(f.you, "WEB-1", "Doing")
	time.Sleep(2500 * time.Millisecond)
	f.move(f.you, "WEB-1", "To do")
	if r = watch(t, args("--since", since)...).result(); r.told() != "card.moved WEB-1" {
		t.Errorf("%+v", r)
	}
}

func TestWatchRemembers(t *testing.T) {
	f := newFlow(t)
	f.add("Ideas", "One")
	say := func(text string) {
		t.Helper()
		f.you.ok("POST", "/api/v1/cards/WEB-1/comments", obj{"text": text}, nil)
	}
	file := filepath.Join(t.TempDir(), "seq")
	args := []string{"WEB", "--only", "comment.created", "--once", "--remember", file}
	refused(t, 2, "since remember", "watch", "WEB", "--since", "1", "--remember", file)

	say("Before")
	w := watch(t, args...)
	w.until(&w.errs, "Watching for changes after ")
	say("First")
	if s := w.ends(0); !strings.Contains(s, ": First\n") {
		t.Error(s)
	}
	say("Second")
	say("Third")
	for _, want := range []string{"Second", "Third"} {
		if s := watch(t, args...).ends(0); !strings.Contains(s, ": "+want+"\n") || strings.Count(s, "\n") != 1 {
			t.Errorf("%s isn't %q", s, want)
		}
	}
	// With nothing to show, it keeps the place where it started too.
	w = watch(t, args...)
	w.until(&w.errs, "Watching for changes after ")
	if err := os.WriteFile(file, []byte("notes"), 0o600); err != nil {
		t.Fatal(err)
	}
	refused(t, 2, "something else in it", append([]string{"watch"}, args...)...)
}

// Without a sign-in, watching gets in exactly where a browser does.
func TestWatchWithoutSignIn(t *testing.T) {
	for name, trust := range map[string][]string{"local": {}, "elsewhere": {"127.0.0.1"}} {
		t.Run(name, func(t *testing.T) {
			in := start(t, func(c *config.Config) { c.TrustedProxies = trust })
			cliHome(t)
			t.Setenv("BOARDIE_URL", in.url)
			t.Setenv("BOARDIE_KEY", "")
			if name == "elsewhere" {
				// The way in from outside: a proxy says so.
				at, _ := url.Parse(in.url)
				proxy := &httputil.ReverseProxy{FlushInterval: -1, Rewrite: func(r *httputil.ProxyRequest) {
					r.SetURL(at)
					r.Out.Header.Set("X-Forwarded-For", outside)
				}}
				front := httptest.NewServer(proxy)
				t.Cleanup(front.Close)
				t.Setenv("BOARDIE_URL", front.URL)
				near := in.from(home)
				near.ok("POST", "/api/v1/setup/skip", nil, nil)
				near.ok("POST", "/api/v1/boards", obj{"name": "Website", "code": "WEB"}, nil)
				refused(t, 4, "Sign in", "watch", "WEB")
				return
			}
			near := in.from("")
			refused(t, 4, "Sign in", "watch") // nobody has set it up
			near.ok("POST", "/api/v1/setup/skip", nil, nil)
			near.ok("POST", "/api/v1/boards", obj{"name": "Website", "code": "WEB"}, nil)
			refused(t, 4, "not signed in", "board", "list")
			w := watch(t, "WEB")
			w.until(&w.errs, "Watching for changes after ")
			near.ok("PATCH", "/api/v1/boards/WEB", obj{"name": "Site"}, nil)
			w.until(&w.out, "Owner renamed this board")

			// A key that doesn't work is refused, also here.
			t.Setenv("BOARDIE_KEY", "made-up")
			refused(t, 4, "", "watch", "WEB")
			t.Setenv("BOARDIE_KEY", "")

			// It ends when signing in is needed from then on.
			near.ok("PUT", "/api/v1/password", obj{"email": email, "password": password}, nil)
			near.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "ask"}, nil)
			w.ends(4)
		})
	}
}
