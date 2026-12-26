package app_test

import (
	"encoding/json"
	"net/url"
	"regexp"
	"strings"
	"testing"

	"github.com/ubermuda/boardie/internal/core"
)

const isPaused = "The owner has paused your access"

type listed struct {
	ID, Name         string
	ReadOnly, Paused bool
	LastActiveAt     string
}

func (c *client) agents() map[string]listed {
	c.in.t.Helper()
	var all []listed
	c.ok("GET", "/api/v1/agents", nil, &all)
	out := map[string]listed{}
	for _, a := range all {
		out[a.Name] = a
	}
	return out
}

func (c *client) pause(id string, yes bool) {
	c.in.t.Helper()
	c.ok("PATCH", "/api/v1/agents/"+id, obj{"paused": yes}, nil)
}

// A paused agent gets nowhere, also not with calls that somebody adds later. Those are
// found here by themselves.
func TestPausedAgents(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	agent, id := in.reader(owner, "Watcher")
	other, otherID := in.agent(owner, "Other")
	b := owner.board("Plans")
	agent.ok("GET", "/api/v1/boards", nil, nil)
	before := owner.agents()["Watcher"]
	r := &reading{by: other, still: map[string]<-chan sent{"agent": agent.follow(""), "one board": agent.follow("?board=" + b.Board.ID), "other": other.follow("")}}

	owner.pause(id, true)
	ends(t, r.still["one board"])
	delete(r.still, "one board")
	r.loses(t, "agent")

	var reference struct {
		Paths map[string]map[string]json.RawMessage
	}
	owner.ok("GET", "/api/openapi.json", nil, &reference)
	param, tried := regexp.MustCompile(`\{\w+\}`), 0
	for path, calls := range reference.Paths {
		for method := range calls {
			tried++
			status, head, body := agent.send(strings.ToUpper(method), param.ReplaceAllString(path, b.Board.ID), nil)
			if status != 403 || !strings.Contains(string(body), isPaused) || head.Get("WWW-Authenticate") != "" {
				t.Errorf("%s %s: %d %v %s", method, path, status, head, body)
			}
		}
	}
	if tried < 60 {
		t.Fatalf("only %d calls were tried", tried)
	}
	// Told to sign in, a program would ask for access again or throw its key away.
	status, head, body := agent.send("POST", "/mcp", obj{"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
	if status != 403 || !strings.Contains(string(body), isPaused) || head.Get("WWW-Authenticate") != "" {
		t.Fatalf("mcp: %d %v %s", status, head, body)
	}
	if now := owner.agents()["Watcher"]; !now.Paused || !now.ReadOnly || now.LastActiveAt != before.LastActiveAt {
		t.Fatalf("%+v, was %+v", now, before)
	}

	// No agent can pause or resume one, not even itself.
	for _, c := range []*client{agent, other} {
		for _, x := range []string{id, otherID} {
			for _, yes := range []bool{true, false} {
				c.fails(403, "PATCH", "/api/v1/agents/"+x, obj{"paused": yes})
			}
		}
		c.fails(403, "POST", "/api/v1/password", obj{"current": password, "password": "another good one", "pauseAgents": []string{otherID}})
	}

	owner.ok("PATCH", "/api/v1/agents/"+id, obj{"name": "Looker"}, nil) // leaves it paused
	agent.fails(403, "GET", "/api/v1/boards", nil)
	owner.pause(id, false)
	agent.ok("GET", "/api/v1/boards", nil, nil)
	agent.mcp("2026-07-28").call("list_boards", obj{}, nil)
	agent.fails(403, "POST", "/api/v1/boards", obj{"name": "Mine"}) // still read-only
	if a := owner.agents(); a["Looker"].Paused || a["Other"].Paused {
		t.Fatalf("%+v", a)
	}
}

// An approved agent keeps its connection: it can renew its tokens, which give no access
// until it is resumed.
func TestPausedApprovedAgent(t *testing.T) {
	in := start(t)
	owner, agent := in.setUp(), in.from(outside)
	id, verifier := agent.register("http://localhost/callback"), fresh()
	q := owner.approve(ask(in, id, obj{"code_challenge": challenge(verifier), "resource": in.url}), "Claude Code")
	status, first := agent.form("/oauth/token", url.Values{
		"grant_type": {"authorization_code"}, "code": {q.Get("code")}, "client_id": {id}, "code_verifier": {verifier},
		"redirect_uri": {"http://localhost:4567/callback"}, "resource": {in.url},
	})
	if status != 200 {
		t.Fatalf("%d %+v", status, first)
	}
	stream := in.withKey(first.Access).follow("")
	g := owner.agents()["Claude Code"].ID
	owner.pause(g, true)
	ends(t, stream)
	status, second := agent.form("/oauth/token", url.Values{"grant_type": {"refresh_token"}, "refresh_token": {first.Refresh}, "client_id": {id}})
	if status != 200 {
		t.Fatalf("%d %+v", status, second)
	}
	c := in.withKey(second.Access)
	for _, path := range []string{"/api/v1/boards", "/api/v1/session", "/mcp"} {
		if text := c.fails(403, "GET", path, nil); !strings.Contains(text, isPaused) {
			t.Fatal(text)
		}
	}
	owner.pause(g, false)
	c.ok("GET", "/api/v1/boards", nil, nil)
}

func TestPausingWithThePassword(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	one, id := in.agent(owner, "One")
	two, _ := in.agent(owner, "Two")
	change := func(current, next string, pause ...string) obj {
		return obj{"current": current, "password": next, "pauseAgents": pause}
	}
	const second, third, fourth = "another good one", "a third password", "a fourth password"

	// All or nothing.
	owner.fails(422, "POST", "/api/v1/password", change("not this one", second, id))
	owner.fails(404, "POST", "/api/v1/password", change(password, second, id, string(core.NewID())))
	one.ok("GET", "/api/v1/boards", nil, nil)
	in.from(outside).ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)

	// Nothing is paused unless it is asked for.
	owner.ok("POST", "/api/v1/password", obj{"current": password, "password": second}, nil)
	one.ok("GET", "/api/v1/boards", nil, nil)

	r := &reading{by: two, still: map[string]<-chan sent{"one": one.follow(""), "two": two.follow("")}}
	owner.ok("POST", "/api/v1/password", change(second, third, strings.ToUpper(id)), nil) // IDs work in capitals too
	r.loses(t, "one")
	one.fails(403, "GET", "/api/v1/boards", nil)

	reset := func(password string, pause bool) {
		t.Helper()
		link, err := in.app.Access.NewResetLink(t.Context())
		if err != nil {
			t.Fatal(err)
		}
		_, token, _ := strings.Cut(link, "#")
		stranger := in.from("198.51.100.9")
		stranger.fails(422, "POST", "/api/v1/password/reset", obj{"token": "nope", "password": password, "pauseAgents": true})
		stranger.ok("POST", "/api/v1/password/reset", obj{"token": token, "password": password, "pauseAgents": pause}, nil)
		owner.ok("POST", "/api/v1/session", obj{"email": email, "password": password}, nil)
	}
	reset(fourth, false)
	two.ok("GET", "/api/v1/boards", nil, nil)
	reset(password, true)
	ends(t, r.still["two"])
	two.fails(403, "GET", "/api/v1/boards", nil)
	if a := owner.agents(); !a["One"].Paused || !a["Two"].Paused {
		t.Fatalf("%+v", a)
	}
}

func TestCommandLineWhenPaused(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	script, id := in.agent(owner, "Script")
	owner.board("Plans")
	cliHome(t)
	t.Setenv("BOARDIE_URL", in.url)
	t.Setenv("BOARDIE_KEY", script.key)
	w := watch(t)
	w.until(&w.errs, "Watching for changes after ")

	owner.pause(id, true)
	o := boardie("", "board", "list")
	if o.code != 1 || !strings.Contains(o.errs, isPaused) || strings.Contains(o.errs, "boardie login") {
		t.Fatalf("%+v", o)
	}
	// Watching goes on by itself once it may.
	w.until(&w.errs, isPaused)
	owner.pause(id, false)
	w.until(&w.errs, "Connected again.")
	owner.ok("POST", "/api/v1/boards", obj{"name": "Later"}, nil)
	w.until(&w.out, "Later")
}
