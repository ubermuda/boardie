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
func (c *client) mcp(version string) *mcpClient {
	c.in.t.Helper()
	m := mcp.NewClient(&mcp.Implementation{Name: "test", Version: "1"}, nil)
	s, err := m.Connect(context.Background(), &mcp.StreamableClientTransport{
		Endpoint: c.in.url + "/mcp", HTTPClient: &http.Client{Transport: withHeaders{c}}, DisableStandaloneSSE: true, MaxRetries: -1,
	}, &mcp.ClientSessionOptions{ProtocolVersion: version})
	if err != nil {
		c.in.t.Fatal(err)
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
					ID, Name  string
					CardLimit int
					Cards     []struct{ ID, Title, Checklist string }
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

			var cl struct {
				ID    string
				Items []thing
			}
			var item thing
			m.call("create_checklist", obj{"cardId": first.ID, "name": "Steps"}, &cl)
			m.call("add_checklist_item", obj{"checklistId": cl.ID, "text": "Write"}, &item)
			m.call("update_checklist_item", obj{"itemId": item.ID, "done": true}, nil)
			var note thing
			m.call("add_comment", obj{"cardId": first.ID, "text": "Done soon"}, &note)
			m.call("update_card", obj{"cardId": first.ID, "description": "Second"}, nil)
			var card struct {
				Description string
				Checklists  []struct{ Items []struct{ Done bool } }
				Comments    []struct{ Author, Text string }
				History     []struct {
					ID, Who               string
					HasEarlierDescription bool
				}
			}
			m.call("get_card", obj{"cardId": first.ID}, &card)
			if card.Description != "Second" || !card.Checklists[0].Items[0].Done || card.Comments[0].Author != "Claude Code" || card.History[0].Who != "Claude Code" {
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
			m.call("update_board", obj{"boardId": "GRDN", "code": "YARD"}, nil)
			var y struct {
				Code  string
				Lists []thing
			}
			m.call("get_board", obj{"boardId": "grdn"}, &y)
			m.call("create_card", obj{"listId": y.Lists[0].ID, "title": "Water it"}, &c)
			if y.Code != "YARD" || c.Code != "YARD-1" || c.URL != in.url+"/c/YARD-1" {
				t.Fatalf("%+v %+v", y, c)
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
