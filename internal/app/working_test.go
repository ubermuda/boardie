package app_test

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/core"
)

type sign struct {
	CardID, BoardID, On string
	Who                 struct{ Name, For, PersonID, AgentID string }
}

// sign reads the next message, which has to be one about who is busy.
func (c *client) sign(ch <-chan sent, who, on string) sign {
	c.in.t.Helper()
	m := next(c.in.t, ch)
	var s sign
	if err := json.Unmarshal([]byte(m.data), &s); err != nil || m.event != "working" || m.id != "" || s.Who.Name != who || s.On != on {
		c.in.t.Fatalf("got %+v instead of %s with %q", m, who, on)
	}
	return s
}

func (c *client) change(ch <-chan sent, kind string) {
	c.in.t.Helper()
	if m := next(c.in.t, ch); m.event != "change" || !strings.Contains(m.data, `"type":"`+kind+`"`) {
		c.in.t.Fatalf("got %+v instead of %s", m, kind)
	}
}

func TestShowingWhoIsWorking(t *testing.T) {
	in, sam := trusting(t)
	linda := in.linda()
	b := sam.board("Plans")
	other := sam.board("Private")
	var card, hidden struct{ ID, Code string }
	sam.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "Write it down"}, &card)
	sam.ok("POST", "/api/v1/lists/"+other.Lists[0].ID+"/cards", obj{"title": "Secret"}, &hidden)
	people := "/api/v1/boards/" + b.Board.ID + "/people/" + linda.session().Person.ID
	sam.ok("PUT", people, obj{"role": "write"}, nil)
	script, scriptID := in.agent(sam, "Script")
	at := "/api/v1/cards/" + card.ID
	var before, after struct{ Seq int64 }
	sam.ok("GET", "/api/v1/boards/"+b.Board.ID, nil, &before)

	mine, hers := sam.follow(""), linda.follow("?board="+b.Board.ID)
	linda.ok("POST", at+"/working", obj{"on": "comment"}, nil)
	if s := sam.sign(mine, "Linda", "comment"); s.CardID != card.ID || s.BoardID != b.Board.ID || s.Who.PersonID == "" {
		t.Fatalf("%+v", s)
	}
	// Showing it again says nothing new, and something else does. A code works too.
	linda.ok("POST", at+"/working", obj{"on": "comment"}, nil)
	linda.ok("POST", "/api/v1/cards/"+card.Code+"/working", obj{"on": "description"}, nil)
	sam.sign(mine, "Linda", "description")
	linda.ok("DELETE", at+"/working", nil, nil)
	sam.sign(mine, "Linda", "")

	// Only those on the board hear of it, and nobody hears of themselves.
	sam.ok("POST", "/api/v1/cards/"+hidden.ID+"/working", obj{}, nil)
	script.ok("POST", "/api/v1/cards/"+hidden.ID+"/working", obj{}, nil)
	sam.sign(mine, "Script", "thinking")
	script.ok("POST", at+"/working", obj{"on": "thinking"}, nil)
	sam.sign(mine, "Script", "thinking")
	if s := linda.sign(hers, "Script", "thinking"); s.CardID != card.ID || s.Who.For != "Sam" || s.Who.AgentID != scriptID {
		t.Fatalf("%+v", s)
	}
	sam.ok("GET", "/api/v1/boards/"+b.Board.ID, nil, &after)
	if before.Seq != after.Seq {
		t.Fatal("a sign was saved")
	}

	// Whoever connects later gets the ones there are.
	late := linda.follow("")
	linda.sign(late, "Script", "thinking")

	// Any change by the one who thinks is the answer. What others do is not.
	linda.ok("PATCH", at, obj{"title": "Written down"}, nil)
	linda.change(hers, "card.updated")
	script.ok("POST", at+"/comments", obj{"text": "Done"}, nil)
	linda.change(hers, "comment.created")
	linda.sign(hers, "Script", "")
	// The next one can follow at once.
	script.ok("POST", at+"/working", obj{}, nil)
	linda.sign(hers, "Script", "thinking")
	script.ok("PATCH", at, obj{"title": "Written"}, nil)
	linda.change(hers, "card.updated")
	linda.sign(hers, "Script", "")

	// Writing a comment goes on while the same person ticks or moves something.
	sam.ok("POST", at+"/working", obj{"on": "comment"}, nil)
	linda.sign(hers, "Sam", "comment")
	sam.ok("PATCH", at, obj{"description": "New"}, nil)
	linda.change(hers, "card.updated")
	sam.ok("POST", at+"/comments", obj{"text": "Yes"}, nil)
	linda.change(hers, "comment.created")
	linda.sign(hers, "Sam", "")

	// It goes away by itself.
	sam.ok("POST", at+"/working", obj{"on": "comment", "seconds": 1}, nil)
	linda.sign(hers, "Sam", "comment")
	linda.sign(hers, "Sam", "")

	// Pausing an agent ends its signs.
	script.ok("POST", at+"/working", obj{}, nil)
	linda.sign(hers, "Script", "thinking")
	sam.ok("PATCH", "/api/v1/agents/"+scriptID, obj{"paused": true}, nil)
	linda.sign(hers, "Script", "")

	// Who may only look at the board sees it, but has nothing to show.
	sam.ok("PUT", people, obj{"role": "read"}, nil)
	linda.change(hers, "board.shared")
	linda.fails(403, "POST", at+"/working", obj{})
	linda.fails(404, "POST", "/api/v1/cards/"+hidden.ID+"/working", obj{})
	sam.ok("POST", at+"/working", obj{"on": "description"}, nil)
	linda.sign(hers, "Sam", "description")
	sam.fails(422, "POST", at+"/working", obj{"on": "lunch"})
	sam.fails(422, "POST", at+"/working", obj{"seconds": 1801})

	// An archived card has nobody on it.
	sam.ok("POST", at+"/archive", nil, nil)
	linda.change(hers, "card.archived")
	linda.sign(hers, "Sam", "")
	sam.fails(409, "POST", at+"/working", obj{})
}

func TestWorkingForAgents(t *testing.T) {
	f := newFlow(t)
	f.add("Ideas", "One")
	yours := f.you.follow("")
	if s := worked(t, "", "card", "working", "WEB-1", "--for", "20m"); !strings.Contains(s, "One") {
		t.Error(s)
	}
	f.you.sign(yours, "Script", "thinking")
	worked(t, "", "card", "working", "WEB-1", "--stop")
	f.you.sign(yours, "Script", "")
	refused(t, 1, "", "card", "working", "WEB-1", "--for", "31m")
	refused(t, 3, "", "card", "working", "WEB-9")

	m := f.script.mcp("2026-07-28")
	m.call("working_on_card", obj{"cardId": "WEB-1"}, nil)
	f.you.sign(yours, "Script", "thinking")
	m.call("working_on_card", obj{"cardId": "WEB-1", "on": "description", "minutes": 30}, nil)
	f.you.sign(yours, "Script", "description")
	m.call("working_on_card", obj{"cardId": "WEB-1", "stop": true}, nil)
	f.you.sign(yours, "Script", "")
	m.fails("up to 30 minutes", "working_on_card", obj{"cardId": "WEB-1", "minutes": 31})
	m.fails("up to 30 minutes", "working_on_card", obj{"cardId": "WEB-1", "minutes": 1 << 53}) // that many wrap around to a few
	m.fails("thinking, comment, or description", "working_on_card", obj{"cardId": "WEB-1", "on": "lunch"})
}

// An agent that waits for quiet also waits for somebody who is still writing.
func TestWatchWaitsForWriters(t *testing.T) {
	f := newFlow(t)
	f.add("Ideas", "One")
	f.add("Ideas", "Two")
	w := watch(t, "WEB", "--only", "comments", "--by", "people", "--quiet", "1", "--once", "--json")
	w.until(&w.errs, "Watching for changes after ")
	say := func(text string) { f.you.ok("POST", "/api/v1/cards/WEB-1/comments", obj{"text": text}, nil) }
	say("First")
	f.you.ok("POST", "/api/v1/cards/WEB-1/working", obj{"on": "comment"}, nil)
	f.you.ok("POST", "/api/v1/cards/WEB-2/working", obj{"on": "comment"}, nil) // not waited for
	time.Sleep(2500 * time.Millisecond)
	if s := w.out.String(); s != "" {
		t.Fatal("it didn't wait:", s)
	}
	say("Second")
	if s := w.result().told(); s != "comment.created WEB-1, comment.created WEB-1" {
		t.Error(s)
	}
}

// The event that takes somebody off a board can come after a sign from there.
func TestSignsStopWithTheAccess(t *testing.T) {
	in, sam := trusting(t)
	linda := in.linda()
	first, second := sam.board("Plans"), sam.board("Garden")
	id := linda.session().Person.ID
	at := map[string]string{}
	for _, b := range []boardView{first, second} {
		var card thing
		sam.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "Card"}, &card)
		sam.ok("PUT", "/api/v1/boards/"+b.Board.ID+"/people/"+id, obj{"role": "write"}, nil)
		at[b.Board.ID] = "/api/v1/cards/" + card.ID + "/working"
	}
	hers := linda.follow("")
	if err := in.app.DB.RemoveBoardPerson(t.Context(), core.ID(first.Board.ID), core.ID(id)); err != nil { // without the event
		t.Fatal(err)
	}
	sam.ok("POST", at[first.Board.ID], obj{"on": "comment"}, nil)
	sam.ok("POST", at[second.Board.ID], obj{"on": "comment"}, nil)
	if s := linda.sign(hers, "Sam", "comment"); s.BoardID != second.Board.ID {
		t.Fatalf("she hears of a board she isn't on: %+v", s)
	}
}
