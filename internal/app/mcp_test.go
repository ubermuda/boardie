package app_test

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type withHeaders struct{ c *client }

func (t withHeaders) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.Header.Set("X-Forwarded-For", t.c.from)
	r.Header.Set("Authorization", "Bearer "+t.c.key)
	return http.DefaultTransport.RoundTrip(r)
}

type mcpClient struct {
	t *testing.T
	s *mcp.ClientSession
}

// mcp connects like an agent does.
func (c *client) mcp(version string) *mcpClient { return c.mcpAs("test", version) }

func (c *client) mcpAs(app, version string) *mcpClient {
	c.in.t.Helper()
	m := mcp.NewClient(&mcp.Implementation{Name: app, Version: "1"}, nil)
	s, err := m.Connect(context.Background(), &mcp.StreamableClientTransport{
		Endpoint: c.in.url + "/mcp", HTTPClient: &http.Client{Transport: withHeaders{c}}, DisableStandaloneSSE: true, MaxRetries: -1,
	}, &mcp.ClientSessionOptions{ProtocolVersion: version})
	if err != nil {
		c.in.t.Fatal(err)
	}
	if got := s.InitializeResult().Instructions; !strings.Contains(got, c.in.url+"/agents.md") {
		c.in.t.Fatalf("the instructions don't say where the guide is: %s", got)
	}
	if got := s.InitializeResult().Instructions; !strings.Contains(got, c.in.url+"/b/HOME-42 ") || strings.Contains(got, "%!") {
		c.in.t.Fatalf("the instructions don't say how links look: %s", got)
	}
	if got := s.InitializeResult().ProtocolVersion; got != version {
		c.in.t.Fatalf("speaks %s, want %s", got, version)
	}
	c.in.t.Cleanup(func() { s.Close() })
	return &mcpClient{c.in.t, s}
}

func (m *mcpClient) try(tool string, args map[string]any) (*mcp.CallToolResult, string) {
	m.t.Helper()
	r, err := m.s.CallTool(context.Background(), &mcp.CallToolParams{Name: tool, Arguments: args})
	if err != nil {
		m.t.Fatalf("%s: %v", tool, err)
	}
	text := ""
	for _, c := range r.Content {
		if t, ok := c.(*mcp.TextContent); ok {
			text += t.Text
		}
	}
	return r, text
}

func (m *mcpClient) call(tool string, args map[string]any, into any) {
	m.t.Helper()
	r, text := m.try(tool, args)
	if r.IsError {
		m.t.Fatalf("%s: %s", tool, text)
	}
	if into != nil {
		b, _ := json.Marshal(r.StructuredContent)
		if err := json.Unmarshal(b, into); err != nil {
			m.t.Fatalf("%s: %v in %s", tool, err, b)
		}
	}
}

func (m *mcpClient) fails(want, tool string, args map[string]any) {
	m.t.Helper()
	if r, text := m.try(tool, args); !r.IsError || !strings.Contains(text, want) {
		m.t.Fatalf("%s: got %q, want an error with %q", tool, text, want)
	}
}

type obj = map[string]any

type thing struct{ ID string }

func TestMCP(t *testing.T) {
	for _, version := range []string{"2026-07-28", "2025-11-25"} {
		t.Run(version, func(t *testing.T) {
			in := start(t)
			owner := in.setUp()
			agent, _ := in.agent(owner, "Claude Code")
			m := agent.mcp(version)

			var b struct {
				ID, URL string
				Lists   []struct {
					ID, Name             string
					CardLimit            int
					ShowLast, OlderCards int
					Cards                []struct{ ID, Title, Checklist string }
				}
			}
			m.call("create_board", obj{"name": "Launch", "color": "forest"}, &b)
			if b.ID == "" || !strings.HasPrefix(b.URL, in.url+"/b/") {
				t.Fatalf("%+v", b)
			}
			var list, first, second, third thing
			m.call("create_list", obj{"boardId": b.ID, "name": "Ideas", "first": true}, &list)
			m.call("update_list", obj{"listId": list.ID, "cardLimit": 2}, nil)
			m.call("create_card", obj{"listId": list.ID, "title": "One", "description": "**First**"}, &first)
			m.call("create_card", obj{"listId": list.ID, "title": "Two"}, &second)
			m.call("create_card", obj{"listId": list.ID, "title": "Three", "after": first.ID}, &third)
			m.call("move_card", obj{"cardId": second.ID, "listId": list.ID, "first": true}, nil)
			m.call("get_board", obj{"boardId": b.ID}, &b)
			got := ""
			for _, c := range b.Lists[0].Cards {
				got += c.Title + " "
			}
			if b.Lists[0].Name != "Ideas" || b.Lists[0].CardLimit != 2 || got != "Two One Three " {
				t.Fatalf("%q in %+v", got, b.Lists[0])
			}
			m.call("update_list", obj{"listId": list.ID, "showLast": 1}, nil)
			m.call("get_board", obj{"boardId": b.ID}, &b)
			if l := b.Lists[0]; l.ShowLast != 1 || l.OlderCards != 2 || len(l.Cards) != 1 || l.Cards[0].Title != "Three" {
				t.Fatalf("%+v", l)
			}
			b.Lists = nil
			m.call("get_board", obj{"boardId": b.ID, "lists": []string{"Ideas"}}, &b)
			if l := b.Lists[0]; l.OlderCards != 0 || len(l.Cards) != 3 {
				t.Fatalf("%+v", l)
			}
			m.call("update_list", obj{"listId": list.ID, "showLast": 0}, nil)

			var cl struct {
				ID    string
				Items []thing
			}
			var item thing
			m.fails("Item 2", "create_checklist", obj{"cardId": first.ID, "name": "Half", "items": []string{"one", " "}})
			m.call("create_checklist", obj{"cardId": first.ID, "name": "Steps"}, &cl)
			m.call("add_checklist_item", obj{"checklistId": cl.ID, "text": "Write"}, &item)
			m.call("update_checklist_item", obj{"itemId": item.ID, "done": true}, nil)
			var note thing
			m.call("add_comment", obj{"cardId": first.ID, "text": "Done soon"}, &note)
			var to, wrong thing
			m.call("add_link", obj{"cardId": first.ID, "url": "https://example.com/pull/1", "name": "Pull request"}, &to)
			m.call("add_link", obj{"cardId": first.ID, "url": "https://example.com/wrong", "name": "Wrong"}, &wrong)
			m.fails("already on this card", "add_link", obj{"cardId": first.ID, "url": "https://example.com/pull/1"})
			m.fails("https://", "add_link", obj{"cardId": first.ID, "url": "javascript:alert(1)"})
			m.call("delete_link", obj{"linkId": wrong.ID}, nil)
			m.call("update_card", obj{"cardId": first.ID, "description": "Second"}, nil)
			var card struct {
				Description string
				Checklists  []struct{ Items []struct{ Done bool } }
				Comments    []struct{ Author, Text string }
				Links       []struct{ ID, URL, Name string }
				List        string
				History     []struct {
					ID, Who               string
					HasEarlierDescription bool
				}
			}
			m.call("get_card", obj{"cardId": first.ID}, &card)
			m.call("get_card_history", obj{"cardId": first.ID}, &card)
			if card.Description != "Second" || card.List != "Ideas" || !card.Checklists[0].Items[0].Done || card.Comments[0].Author != "Claude Code" || card.History[0].Who != "Claude Code" ||
				len(card.Links) != 1 || card.Links[0].ID != to.ID || card.Links[0].URL != "https://example.com/pull/1" || card.Links[0].Name != "Pull request" {
				t.Fatalf("%+v", card)
			}
			var before struct{ Text string }
			m.call("get_earlier_description", obj{"historyId": card.History[0].ID}, &before)
			if before.Text != "**First**" {
				t.Fatalf("%q", before.Text)
			}

			m.fails("archive", "delete", obj{"type": "card", "id": first.ID})
			m.call("archive", obj{"type": "card", "id": first.ID}, nil)
			var old struct{ Items []struct{ ID, Name string } }
			m.call("list_archive", obj{}, &old)
			if len(old.Items) != 1 || old.Items[0].Name != "One" {
				t.Fatalf("%+v", old)
			}
			m.call("restore", obj{"type": "card", "id": first.ID}, nil)
			m.call("archive", obj{"type": "card", "id": first.ID}, nil)
			m.call("delete", obj{"type": "card", "id": first.ID}, nil)
			m.fails("doesn’t exist", "get_card", obj{"cardId": first.ID})
			if _, text := m.try("get_card", obj{"cardId": "first"}); text != `"first" is not a valid ID or code.` {
				t.Fatalf("%q", text)
			}
			// Codes.
			var c struct{ ID, Code, URL string }
			m.call("create_board", obj{"name": "Garden", "code": "grdn"}, &c)
			if c.URL != in.url+"/b/GRDN" {
				t.Fatalf("%+v", c)
			}
			m.call("update_board", obj{"boardId": "GRDN", "code": "YARD"}, &c)
			if c.Code != "YARD" || c.URL != in.url+"/b/YARD" {
				t.Fatalf("%+v", c)
			}
			var y struct {
				Code  string
				Lists []thing
			}
			m.call("get_board", obj{"boardId": "grdn"}, &y)
			m.call("create_card", obj{"listId": y.Lists[0].ID, "title": "Water it"}, &c)
			if y.Code != "YARD" || c.Code != "YARD-1" || c.URL != in.url+"/b/YARD-1" {
				t.Fatalf("%+v %+v", y, c)
			}
			var found struct{ Cards []struct{ URL string } }
			m.call("find_cards", obj{"text": "water"}, &found)
			if len(found.Cards) != 1 || found.Cards[0].URL != in.url+"/b/YARD-1" {
				t.Fatalf("%+v", found)
			}
			m.call("add_comment", obj{"cardId": "yard-1", "text": "Done"}, nil)
			m.call("archive", obj{"type": "card", "id": "GRDN-1"}, nil)
			m.fails("has the code YARD", "create_board", obj{"name": "Other", "code": "YARD"})
			m.fails("still leads there", "create_board", obj{"name": "Other", "code": "GRDN"})
			m.fails("not both", "create_list", obj{"boardId": b.ID, "name": "Both", "first": true, "after": list.ID})
			m.fails("not both", "move_card", obj{"cardId": second.ID, "listId": list.ID, "first": true, "after": third.ID})
			m.fails("a name", "attach_file", obj{"cardId": second.ID, "name": " ", "text": "hello"})

			if text := owner.fails(422, "GET", "/api/v1/cards/first", nil); strings.Contains(text, "encode") {
				t.Fatalf("%q", text)
			}

			// The person sees it under the agent's name.
			var seen struct {
				History []struct{ Actor struct{ Name string } }
			}
			owner.ok("GET", "/api/v1/cards/"+second.ID, nil, &seen)
			if seen.History[0].Actor.Name != "Claude Code" {
				t.Fatalf("%+v", seen)
			}
		})
	}
}

func TestMCPNeedsAnAgent(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	owner.ok("PATCH", "/api/v1/settings/sign-in", obj{"localSignIn": "skip"}, nil)
	agent, id := in.agent(owner, "Claude Code")
	ping := obj{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": obj{"name": "list_boards", "arguments": obj{}}}
	head := map[string]string{"Accept": "application/json, text/event-stream", "Mcp-Protocol-Version": "2025-11-25"}
	agent.head = head
	agent.ok("POST", "/mcp", ping, nil)
	for name, c := range map[string]*client{"stranger": in.from(outside), "neighbour": in.from(home), "person": owner, "bad key": in.withKey("kb_nope"), "bad token": in.withKey("nope")} {
		c.head = head
		status, h, b := c.send("POST", "/mcp", ping)
		if status != 401 || !strings.Contains(h.Get("WWW-Authenticate"), in.url+"/.well-known/oauth-protected-resource/mcp") {
			t.Errorf("%s got %d %v %s", name, status, h, b)
		}
	}
	owner.head = nil
	owner.ok("DELETE", "/api/v1/agents/"+id, nil, nil)
	agent.fails(401, "POST", "/mcp", ping)
}

// TestAgentIcons checks that an icon is picked once, and never over a choice.
func TestAgentIcons(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	icon := func(id string) string {
		t.Helper()
		var all []struct{ ID, Icon string }
		owner.ok("GET", "/api/v1/agents", nil, &all)
		for _, a := range all {
			if a.ID == id {
				return a.Icon
			}
		}
		t.Fatal("no such agent")
		return ""
	}
	want := func(id, icon2 string) {
		t.Helper()
		if got := icon(id); got != icon2 {
			t.Fatalf("got %q, want %q", got, icon2)
		}
	}
	var b struct{ Lists []thing }
	var c, said struct {
		ID     string
		Author struct{ Icon string }
	}
	owner.ok("POST", "/api/v1/boards", obj{"name": "Icons"}, &c)
	owner.ok("GET", "/api/v1/boards/"+c.ID, nil, &b)
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "x"}, &c)

	for _, version := range []string{"2026-07-28", "2025-11-25"} {
		agent, id := in.agent(owner, "Helper "+version)
		agent.ok("POST", "/api/v1/cards/"+c.ID+"/comments", obj{"text": "Before"}, &said)
		want(id, "")
		agent.mcpAs("something", version).call("list_boards", obj{}, nil)
		want(id, "")
		stream := owner.follow("")
		agent.mcpAs("claude-code", version).call("list_boards", obj{}, nil)
		want(id, "claude")
		if e := next(t, stream); !strings.Contains(e.data, `"icon":"claude"`) {
			t.Fatalf("%+v", e)
		}
		// What it said before has it too.
		var card struct {
			Comments []struct{ Author struct{ Icon string } }
		}
		owner.ok("GET", "/api/v1/cards/"+c.ID, nil, &card)
		for _, m := range card.Comments {
			if m.Author.Icon != "claude" {
				t.Fatalf("%+v", card)
			}
		}
		agent.mcpAs("codex-mcp-client", version).call("list_boards", obj{}, nil)
		want(id, "claude")
	}

	agent, id := in.agent(owner, "Codex")
	want(id, "codex")
	owner.ok("PATCH", "/api/v1/agents/"+id, obj{"icon": "letter"}, nil)
	agent.mcpAs("codex-mcp-client", "2026-07-28").call("list_boards", obj{}, nil)
	want(id, "letter")
	owner.ok("PATCH", "/api/v1/agents/"+id, obj{"name": "Nightly", "icon": "clock"}, nil)
	agent.ok("POST", "/api/v1/cards/"+c.ID+"/comments", obj{"text": "Hi"}, &said)
	if want(id, "clock"); said.Author.Icon != "clock" {
		t.Fatalf("%+v", said)
	}
	owner.fails(422, "PATCH", "/api/v1/agents/"+id, obj{"icon": "https://example.com/x.png"})
	agent.fails(403, "PATCH", "/api/v1/agents/"+id, obj{"icon": "bug"})
}

// TestAnswersCanGrow checks that an agent that connected before an update still
// takes the answers after it. It keeps the old descriptions of the tools, and
// refuses an answer that doesn't fit them.
func TestAnswersCanGrow(t *testing.T) {
	in := start(t)
	agent, _ := in.agent(in.setUp(), "Helper")
	list, err := agent.mcp("2026-07-28").s.ListTools(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	var walk func(at string, v any)
	walk = func(at string, v any) {
		switch v := v.(type) {
		case []any:
			for _, x := range v {
				walk(at, x)
			}
		case map[string]any:
			// It is false, or the schema that matches nothing.
			extra, limited := v["additionalProperties"]
			if _, ok := v["properties"]; ok && limited {
				t.Errorf("%s limits which fields there can be: %v", at, extra)
			}
			if must, ok := v["required"].([]any); ok {
				t.Errorf("%s says that some fields are always there: %v", at, must)
			}
			for k, x := range v {
				walk(at+"."+k, x)
			}
		}
	}
	described := 0
	for _, tool := range list.Tools {
		if tool.OutputSchema == nil {
			continue
		}
		described++
		b, _ := json.Marshal(tool.OutputSchema)
		var v any
		json.Unmarshal(b, &v)
		walk(tool.Name, v)
	}
	if described < 20 {
		t.Fatalf("only %d tools say what they answer", described)
	}
}
