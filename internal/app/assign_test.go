package app_test

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestAssigning(t *testing.T) {
	in, owner := trusting(t)
	laura := in.laura()
	lauraID := laura.session().Person.ID
	b := owner.board("Plans")
	member := "/api/v1/boards/" + b.Board.ID + "/people/" + lauraID
	owner.ok("PUT", member, obj{"role": "write"}, nil)
	codex, codexID := in.agent(laura, "Codex")
	claude, claudeID := in.agent(owner, "Claude")

	type somebody struct {
		Name, For, PersonID, AgentID, Color string
		Automated                           bool
	}
	type card struct {
		ID, Code, Title string
		Assignee        *somebody
	}
	var c card
	owner.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "Tiles", "assignee": "laura"}, &c)
	if c.Assignee == nil || c.Assignee.PersonID != lauraID || c.Assignee.Name != "Laura" || c.Assignee.Color != "rose" {
		t.Fatalf("%+v", c.Assignee)
	}
	at := "/api/v1/cards/" + c.ID
	// Reads agree with what the change answered.
	has := func(want string) {
		t.Helper()
		var board struct{ Cards []card }
		var one struct {
			Card    card
			History []struct{ Text string }
		}
		var found struct{ Cards []card }
		owner.ok("GET", "/api/v1/boards/"+b.Board.ID, nil, &board)
		owner.ok("GET", at, nil, &one)
		owner.ok("GET", "/api/v1/cards?text=tiles", nil, &found)
		for _, v := range []card{board.Cards[0], one.Card, found.Cards[0]} {
			got := "nobody"
			if v.Assignee != nil {
				got = v.Assignee.Name
			}
			if got != want {
				t.Errorf("%s, want %s", got, want)
			}
		}
	}
	past := func(want string) {
		t.Helper()
		var one struct{ History []struct{ Text string } }
		owner.ok("GET", at, nil, &one)
		if got := one.History[0].Text; got != want {
			t.Errorf("%q, want %q", got, want)
		}
	}
	assign := func(c *client, to string) { t.Helper(); c.ok("PATCH", at, obj{"assignee": to}, nil) }
	has("Laura")
	past("assigned this card to Laura")

	heard := laura.follow("")
	assign(owner, "Claude")
	has("Claude")
	past("assigned this card to Claude")
	var e struct {
		Type     string
		Assignee somebody
	}
	if err := json.Unmarshal([]byte(next(t, heard).data), &e); err != nil || e.Type != "card.assigned" || e.Assignee.AgentID != claudeID || e.Assignee.For != "Sam" {
		t.Fatalf("%v %+v", err, e)
	}
	assign(laura, "me")
	past("took this card")
	assign(laura, "")
	has("nobody")
	past("left this card")
	assign(laura, codexID)
	has("Codex")
	assign(owner, "")
	past("removed Codex for Laura from this card")

	// Only people on the board, and agents of your own.
	for _, who := range []string{"Codex", "Nobody", codexID} {
		if says := owner.fails(404, "PATCH", at, obj{"assignee": who}); !strings.Contains(says, "It can be: Sam, Laura, Claude.") {
			t.Error(says)
		}
	}
	in.agent(owner, "Laura")
	if says := owner.fails(409, "PATCH", at, obj{"title": "New", "assignee": "Laura"}); !strings.Contains(says, lauraID) {
		t.Error(says)
	}
	var none struct{ Cards []card }
	if owner.ok("GET", "/api/v1/cards?text=new", nil, &none); len(none.Cards) != 0 {
		t.Error("renamed it anyway")
	}
	owner.ok("PATCH", at, obj{"title": "Tiles, new", "assignee": lauraID}, &c)
	if c.Title != "Tiles, new" || c.Assignee == nil {
		t.Fatalf("%+v", c)
	}

	// Moving or renaming a card leaves it with whoever has it.
	owner.ok("POST", at+"/move", obj{"listId": "Done"}, nil)
	has("Laura")

	// Over MCP.
	m := codex.mcp("2026-07-28")
	var seen struct{ Assignee string }
	m.call("update_card", obj{"cardId": c.Code, "assignee": "me"}, nil)
	m.call("get_card", obj{"cardId": c.Code}, &seen)
	if seen.Assignee != "Codex" {
		t.Error(seen)
	}
	claude.mcp("2026-07-28").call("get_card", obj{"cardId": c.Code}, &seen)
	if seen.Assignee != "Codex for Laura" {
		t.Error(seen)
	}

	// Somebody who goes, and what they connected, don't keep cards.
	laura.ok("DELETE", "/api/v1/agents/"+codexID, nil, nil)
	has("nobody")
	past("removed Codex from this card")
	again, _ := in.agent(laura, "Codex")
	assign(again, "me")
	owner.ok("DELETE", member, nil, nil)
	has("nobody")
	past("removed Codex for Laura from this card")
	owner.ok("PUT", member, obj{"role": "read"}, nil)
	assign(owner, lauraID)
	laura.fails(403, "PATCH", at, obj{"assignee": ""})
	owner.ok("POST", at+"/archive", nil, nil)
	owner.ok("DELETE", "/api/v1/people/"+lauraID, nil, nil)
	owner.ok("POST", at+"/restore", nil, nil)
	has("nobody")
}
