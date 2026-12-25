package app_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/cli"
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
