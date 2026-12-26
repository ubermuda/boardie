package app_test

import (
	"encoding/json"
	"strings"
	"testing"
)

// TestSeveralCards reads, finds and changes cards the short way, over MCP, the
// API and the command line.
func TestSeveralCards(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	agent, _ := in.agent(owner, "Claude Code")
	m := agent.mcp("2026-07-28")
	m.call("create_board", obj{"name": "Home"}, nil)
	for _, title := range []string{"One", "Two", "Three"} {
		m.call("create_card", obj{"boardId": "HOME", "listId": "to do", "title": title, "description": "About " + title}, nil)
	}
	var changed struct {
		Cards []struct {
			Code, List string
			CommentIDs []string
		}
	}
	m.call("update_cards", obj{"cards": []obj{
		{"cardId": "HOME-1", "listId": "Done", "comment": "Finished"},
		{"cardId": "HOME-2", "replace": []obj{{"old": "About", "new": "All about"}}},
	}}, &changed)
	if len(changed.Cards) != 2 || changed.Cards[0].List != "Done" || len(changed.Cards[0].CommentIDs) != 1 || changed.Cards[1].Code != "HOME-2" {
		t.Fatalf("%+v", changed)
	}
	var said struct{ ID, Author string }
	m.call("update_comment", obj{"commentId": changed.Cards[0].CommentIDs[0], "text": "Finished, and tested"}, &said)
	if said.Author != "Claude Code" {
		t.Fatalf("%+v", said)
	}

	type part struct {
		Lists []struct {
			Name  string
			Cards []struct {
				Code, Description string
				CommentTexts      []struct{ Text string }
			}
		}
	}
	var b part
	m.call("get_board", obj{"boardId": "HOME", "lists": []string{"done"}, "descriptions": true, "comments": true}, &b)
	if len(b.Lists) != 1 || len(b.Lists[0].Cards) != 1 || b.Lists[0].Cards[0].Description != "About One" || b.Lists[0].Cards[0].CommentTexts[0].Text != "Finished, and tested" {
		t.Fatalf("%+v", b)
	}
	var found struct {
		Cards []struct{ Code, List, Board string }
	}
	m.call("find_cards", obj{"text": "all ABOUT"}, &found)
	if len(found.Cards) != 1 || found.Cards[0].Code != "HOME-2" || found.Cards[0].List != "To do" || found.Cards[0].Board != "Home" {
		t.Fatalf("%+v", found)
	}
	m.fails("HOME-2: There is no list called “Later” on this board. It has: “To do”, “Doing”, “Done”. No card was changed.", "update_cards",
		obj{"cards": []obj{{"cardId": "HOME-3", "listId": "Doing"}, {"cardId": "HOME-2", "listId": "Later"}}})
	m.fails("read the card again", "update_cards", obj{"cards": []obj{{"cardId": "HOME-3", "replace": []obj{{"old": "gone", "new": ""}}}}})

	// The API, and what an open board gets.
	stream := owner.follow("")
	var out []struct {
		ListName string
		Card     struct{ Code string }
	}
	agent.ok("PATCH", "/api/v1/cards", obj{"cards": []obj{{"cardId": "HOME-2", "listId": "Doing"}, {"cardId": "HOME-3", "listId": "Doing", "first": true}}}, &out)
	if len(out) != 2 || out[1].ListName != "Doing" || out[1].Card.Code != "HOME-3" {
		t.Fatalf("%+v", out)
	}
	for _, code := range []string{"HOME-2", "HOME-3"} {
		if e := next(t, stream); !strings.Contains(e.data, `"card.moved"`) || !strings.Contains(e.data, `"code":"`+code+`"`) || !strings.Contains(e.data, `"from":{"id":`) {
			t.Fatalf("%+v", e)
		}
	}
	agent.ok("PATCH", "/api/v1/cards/HOME-2", obj{"replace": []obj{{"old": "All about", "new": "About"}}}, nil)
	agent.fails(409, "PATCH", "/api/v1/cards/HOME-2", obj{"replace": []obj{{"old": "All about", "new": "About"}}})
	agent.fails(404, "PATCH", "/api/v1/cards", obj{"cards": []obj{{"cardId": "HOME-99", "first": true}}})
	agent.fails(422, "PATCH", "/api/v1/cards", obj{"cards": []obj{{"cardId": "HOME-2"}}})
	agent.fails(422, "PATCH", "/api/v1/cards", obj{"cards": []obj{}})
	agent.ok("GET", "/api/v1/boards/HOME?list=To+do&list=doing&include=descriptions,comments", nil, &b)
	if len(b.Lists) != 2 {
		t.Fatalf("%+v", b)
	}
	agent.fails(422, "GET", "/api/v1/boards/HOME?include=everything", nil)
	agent.ok("GET", "/api/v1/cards?text=about&board=home", nil, &found)
	if len(found.Cards) != 3 {
		t.Fatalf("%+v", found)
	}

	// Lists are read once for a batch, but each board has its own, and a card can move twice.
	agent.ok("POST", "/api/v1/boards", obj{"name": "Garden", "code": "GRDN"}, nil)
	m.call("create_card", obj{"boardId": "GRDN", "listId": "to do", "title": "Dig"}, nil)
	agent.ok("PATCH", "/api/v1/cards", obj{"cards": []obj{{"cardId": "GRDN-1", "listId": "Doing"}, {"cardId": "HOME-2", "listId": "Done"}, {"cardId": "GRDN-1", "listId": "Done"}, {"cardId": "HOME-2", "listId": "Doing"}}}, &out)
	if len(out) != 2 || out[0].ListName != "Done" || out[1].ListName != "Doing" {
		t.Fatalf("%+v", out)
	}
	m.call("get_board", obj{"boardId": "GRDN", "lists": []string{"done"}}, &b)
	if len(b.Lists) != 1 || len(b.Lists[0].Cards) != 1 || b.Lists[0].Cards[0].Code != "GRDN-1" {
		t.Fatalf("%+v", b)
	}

	// The command line.
	cliHome(t)
	t.Setenv("BOARDIE_URL", in.url)
	t.Setenv("BOARDIE_KEY", agent.key)
	if s := worked(t, "", "card", "move", "HOME-3", "HOME-1", "Two", "--list", "To do", "--first", "--comment", "Start\nover"); s != "Moved card Three\nMoved card One\nMoved card Two\n" {
		t.Fatal(s)
	}
	s := worked(t, "", "board", "show", "HOME", "--list", "to do", "--with", "descriptions,comments")
	if !strings.Contains(s, "  HOME-3  Three [1 comment]\n    About Three\n") || !strings.Contains(s, "      Start\n      over\n  HOME-1") || strings.Contains(s, "Doing") {
		t.Fatal(s)
	}
	refused(t, 3, "It has", "board", "show", "HOME", "--list", "later")
	worked(t, "", "card", "edit", "HOME-3", "--replace", "About", "--with", "")
	refused(t, 1, "read the card again", "card", "edit", "HOME-3", "--replace", "About", "--with", "x")
	refused(t, 2, "missing [with]", "card", "edit", "HOME-3", "--replace", "x")
	if s := worked(t, "", "card", "find", "about one"); s != "HOME-1  One  in To do on Home\n" {
		t.Fatalf("%q", s)
	}
	if s := worked(t, "", "card", "find", "nothing", "--board", "Home"); !strings.Contains(s, "No card") {
		t.Fatal(s)
	}
	var j []struct{ Comments []struct{ Text string } }
	if err := json.Unmarshal([]byte(worked(t, "", "card", "move", "HOME-1", "-l", "Done", "-c", "Ok", "--json")), &j); err != nil || j[0].Comments[0].Text != "Ok" {
		t.Fatal(j, err)
	}
}

// TestVeryLargeBoard checks that so much text is only read in parts.
func TestVeryLargeBoard(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	agent, _ := in.agent(owner, "Claude Code")
	m := agent.mcp("2026-07-28")
	m.call("create_board", obj{"name": "Home"}, nil)
	text := strings.Repeat("é", 190_000)
	for _, list := range []string{"to do", "done"} {
		for range 7 {
			m.call("create_card", obj{"boardId": "HOME", "listId": list, "title": "Long", "description": text}, nil)
		}
	}
	m.fails("Choose fewer lists", "get_board", obj{"boardId": "HOME", "descriptions": true})
	owner.fails(413, "GET", "/api/v1/boards/HOME?include=descriptions,comments", nil)
	m.call("get_board", obj{"boardId": "HOME", "comments": true}, nil)
	var b struct {
		Lists []struct {
			Cards []struct{ Description string }
		}
	}
	m.call("get_board", obj{"boardId": "HOME", "lists": []string{"done"}, "descriptions": true}, &b)
	if len(b.Lists) != 1 || len(b.Lists[0].Cards) != 7 || b.Lists[0].Cards[6].Description != text {
		t.Fatal("the texts of one list are missing")
	}
	var v struct{ Descriptions []struct{ Text string } }
	owner.ok("GET", "/api/v1/boards/HOME?include=descriptions&list=done", nil, &v)
	if len(v.Descriptions) != 7 {
		t.Fatalf("got %d", len(v.Descriptions))
	}
}
