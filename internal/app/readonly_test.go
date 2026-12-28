package app_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/url"
	"regexp"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/cli"
)

const noChanges = "You have read-only access"

// reader connects a script that can only read.
func (in *install) reader(owner *client, name string) (*client, string) {
	in.t.Helper()
	var v struct {
		Agent struct {
			ID       string
			ReadOnly bool
		}
		Key string
	}
	owner.ok("POST", "/api/v1/agents", obj{"name": name, "readOnly": true}, &v)
	if !v.Agent.ReadOnly {
		in.t.Fatalf("%+v", v)
	}
	return in.withKey(v.Key), v.Agent.ID
}

// Every call and tool that isn't about reading is refused, also the ones that somebody
// adds later. Those are found here by themselves.
func TestReadOnlyAccess(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	reader, id := in.reader(owner, "Watcher")
	b := owner.board("Plans")
	var card, comment thing
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "Write it down"}, &card)
	owner.ok("POST", "/api/v1/cards/"+card.ID+"/comments", obj{"text": "Hello"}, &comment)
	_, file := owner.upload(card.ID, "", "notes.txt", []byte("some text"))
	var before struct{ Seq int64 }
	owner.ok("GET", "/api/v1/boards/"+b.Board.ID, nil, &before)

	stream := reader.follow("")
	for _, path := range []string{"/boards", "/boards/" + b.Board.ID, "/boards/" + b.Board.ID + "/activity", "/cards/" + card.ID, "/cards/" + card.ID + "/history", "/cards?text=write", "/archive"} {
		reader.ok("GET", "/api/v1"+path, nil, nil)
	}
	if status, _, got := reader.send("GET", "/api/v1/attachments/"+file.ID+"/file", nil); status != 200 || string(got) != "some text" {
		t.Fatalf("%d %s", status, got)
	}
	var s struct{ ReadOnly bool }
	if reader.ok("GET", "/api/v1/session", nil, &s); !s.ReadOnly {
		t.Fatal("it isn't told what access it has")
	}

	var reference struct {
		Paths map[string]map[string]json.RawMessage
	}
	reader.ok("GET", "/api/openapi.json", nil, &reference)
	param, tried := regexp.MustCompile(`\{\w+\}`), 0
	for path, calls := range reference.Paths {
		for method := range calls {
			if method = strings.ToUpper(method); method == "GET" {
				continue
			}
			tried++
			if text := reader.fails(403, method, param.ReplaceAllString(path, card.ID), obj{}); !strings.Contains(text, noChanges) {
				t.Errorf("%s %s: %s", method, path, text)
			}
		}
	}
	if tried < 40 {
		t.Fatalf("only %d calls were tried", tried)
	}
	if status, _ := reader.upload(card.ID, "", "more.txt", []byte("more")); status != 403 {
		t.Fatalf("an upload got %d", status)
	}

	for _, version := range []string{"2026-07-28", "2025-11-25"} {
		m := reader.mcpAs("codex-mcp-client", version)
		m.call("list_boards", obj{}, nil)
		m.call("get_board", obj{"boardId": b.Board.ID}, nil)
		m.call("get_card", obj{"cardId": card.ID}, nil)
		m.call("find_cards", obj{"text": "write"}, nil)
		m.call("assigned_cards", obj{}, nil)
		if _, text := m.try("get_attachment", obj{"attachmentId": file.ID}); text != "some text" {
			t.Fatal(text)
		}
		tools, err := m.s.ListTools(t.Context(), nil)
		if err != nil {
			t.Fatal(err)
		}
		reads, changes := 0, 0
		for _, tool := range tools.Tools {
			if tool.Annotations.ReadOnlyHint {
				reads++
				if _, text := m.try(tool.Name, obj{"historyId": card.ID, "cardId": card.ID, "boardId": b.Board.ID, "attachmentId": file.ID}); strings.Contains(text, noChanges) {
					t.Errorf("%s only reads, and was refused", tool.Name)
				}
				continue
			}
			changes++
			m.fails(noChanges, tool.Name, obj{})
		}
		if reads < 7 || changes < 20 {
			t.Fatalf("%d tools read and %d change", reads, changes)
		}
	}

	var after struct{ Seq int64 }
	var agents []struct {
		ID, Icon string
		ReadOnly bool
	}
	// Its icon is picked anyway, because Boardie does that. That is the one new event.
	owner.ok("GET", "/api/v1/agents", nil, &agents)
	owner.ok("GET", "/api/v1/boards/"+b.Board.ID, nil, &after)
	if len(agents) != 1 || agents[0].Icon != "codex" || !agents[0].ReadOnly || after.Seq != before.Seq+1 {
		t.Fatalf("%+v, from %d to %d", agents, before.Seq, after.Seq)
	}

	// The person can change it, and that holds from the next request.
	reader.fails(403, "PATCH", "/api/v1/agents/"+id, obj{"readOnly": false})
	owner.ok("PATCH", "/api/v1/agents/"+id, obj{"readOnly": false}, nil)
	m := reader.mcp("2026-07-28")
	m.call("add_comment", obj{"cardId": card.ID, "text": "Hi"}, nil)
	reader.ok("PATCH", "/api/v1/cards/"+card.ID, obj{"title": "Written"}, nil)
	owner.ok("PATCH", "/api/v1/agents/"+id, obj{"name": "Looker"}, nil) // leaves the access alone
	reader.ok("PATCH", "/api/v1/cards/"+card.ID, obj{"title": "Written down"}, nil)
	owner.ok("PATCH", "/api/v1/agents/"+id, obj{"readOnly": true}, nil)
	m.fails(noChanges, "add_comment", obj{"cardId": card.ID, "text": "Hi"})
	reader.fails(403, "PATCH", "/api/v1/cards/"+card.ID, obj{"title": "Written"})

	// The stream was never interrupted.
	for next(t, stream).event != "change" {
	}
}

func TestAskingForReadOnlyAccess(t *testing.T) {
	in := start(t)
	owner, agent := in.setUp(), in.from(outside)
	id := agent.register("http://localhost/callback")
	n := 0
	// connect asks for a scope, answers, and tells whether the agent can only read.
	connect := func(scope string, answer obj) (asked, got bool, t2 tokens) {
		t.Helper()
		n++
		verifier := fresh()
		_, h, _ := owner.send("GET", ask(in, id, obj{"scope": scope, "code_challenge": challenge(verifier)}), nil)
		_, request, _ := strings.Cut(h.Get("Location"), "=")
		var v struct {
			ReadOnly bool
			URL      string
		}
		owner.ok("GET", "/api/v1/approvals/"+request, nil, &v)
		asked = v.ReadOnly
		body := obj{"approve": true, "name": "Agent " + strings.Repeat("I", n)}
		for k, x := range answer {
			body[k] = x
		}
		owner.ok("POST", "/api/v1/approvals/"+request, body, &v)
		back, _ := url.Parse(v.URL)
		status, t2 := agent.form("/oauth/token", url.Values{
			"grant_type": {"authorization_code"}, "code": {back.Query().Get("code")}, "client_id": {id}, "code_verifier": {verifier},
			"redirect_uri": {"http://localhost:4567/callback"}, "resource": {in.url + "/mcp"},
		})
		if status != 200 {
			t.Fatalf("%d %+v", status, t2)
		}
		r, text := in.withKey(t2.Access).mcp("2025-11-25").try("create_board", obj{"name": "Mine"})
		if r.IsError && !strings.Contains(text, noChanges) {
			t.Fatal(text)
		}
		return asked, r.IsError, t2
	}
	for _, c := range []struct {
		scope      string
		answer     obj
		asked, got bool
	}{
		{"", nil, false, false},
		{"openid offline_access", nil, false, false},
		{"read write", nil, false, false},
		{"read", nil, true, true},
		{"read", obj{"readOnly": false}, true, false},
		{"write", obj{"readOnly": true}, false, true},
	} {
		if asked, got, _ := connect(c.scope, c.answer); asked != c.asked || got != c.got {
			t.Errorf("%q with %v: asked %v, got %v", c.scope, c.answer, asked, got)
		}
	}

	// Renewing the access with more scopes doesn't give more.
	_, _, last := connect("read", nil)
	status, more := agent.form("/oauth/token", url.Values{"grant_type": {"refresh_token"}, "refresh_token": {last.Refresh}, "client_id": {id}, "scope": {"read write"}})
	if status != 200 {
		_, more = agent.form("/oauth/token", url.Values{"grant_type": {"refresh_token"}, "refresh_token": {last.Refresh}, "client_id": {id}})
	}
	in.withKey(more.Access).mcp("2026-07-28").fails(noChanges, "create_board", obj{"name": "Mine"})
}

func TestCommandLineReadOnly(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	b := owner.board("Plans")
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "Write it down"}, nil)
	cliHome(t)
	refused(t, 2, "read-only", "login", in.url, "--read-only", "--with-key")

	var out, errs safe
	done := make(chan int)
	go func() {
		done <- cli.Run(context.Background(), "test", []string{"login", in.url, "--read-only"}, strings.NewReader(""), &out, &errs)
	}()
	at := ""
	for range 100 {
		if at = approveURL.FindString(errs.String()); at != "" {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	_, h, _ := owner.send("GET", strings.TrimPrefix(at, in.url), nil)
	_, request, _ := strings.Cut(h.Get("Location"), "=")
	var v struct {
		ReadOnly bool
		URL      string
	}
	if owner.ok("GET", "/api/v1/approvals/"+request, nil, &v); !v.ReadOnly {
		t.Fatal("it didn't ask for read-only access")
	}
	owner.ok("POST", "/api/v1/approvals/"+request, obj{"approve": true, "name": "Shell", "readOnly": true}, &v)
	in.from("").http.Get(v.URL)
	if code := <-done; code != 0 || !strings.Contains(out.String(), "with read-only access") {
		t.Fatal(code, out.String(), errs.String())
	}
	if s := worked(t, "", "status"); !strings.Contains(s, "read-only access to 1 board.") {
		t.Fatal(s)
	}
	if s := worked(t, "", "status", "--json"); !bytes.Contains([]byte(s), []byte(`"readOnly": true`)) {
		t.Fatal(s)
	}
	worked(t, "", "board", "show", "Plans")
	refused(t, 1, noChanges, "card", "add", "Nope", "--list", "To do", "--board", "Plans")
	refused(t, 1, noChanges, "card", "archive", "Write it down", "--board", "Plans")
}
