package app_test

import (
	"bufio"
	"context"
	"encoding/json"
	"strconv"
	"strings"
	"testing"
	"time"
)

type boardView struct {
	Seq   int64
	Board struct{ ID, Name string }
	Lists []struct{ ID, Name, Position string }
	Cards []struct{ ID, Title, ListID, Position string }
}

func (c *client) board(name string) (v boardView) {
	c.in.t.Helper()
	var b struct{ ID string }
	c.ok("POST", "/api/v1/boards", map[string]any{"name": name}, &b)
	c.ok("GET", "/api/v1/boards/"+b.ID, nil, &v)
	return v
}

func TestLiveUpdates(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	agent, _ := in.agent(owner, "Claude Code")
	b := owner.board("Plans")
	other := owner.board("Other")
	stream := owner.follow("?after=" + strconv.FormatInt(b.Seq, 10) + "&board=" + b.Board.ID)

	var card struct{ ID string }
	before := time.Now()
	h := agent.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", map[string]any{"title": "Now"}, &card)
	e := next(t, stream)
	if took := time.Since(before); took > 200*time.Millisecond {
		t.Errorf("the change took %s to arrive", took)
	}
	if e.event != "change" || e.id != h.Get("Boardie-Seq") || e.id == "" {
		t.Fatalf("event %+v, answer said %q", e, h.Get("Boardie-Seq"))
	}
	var v struct {
		Type, CardID string
		Actor        struct{ Name string }
		Changes      []struct{ Kind string }
	}
	if err := json.Unmarshal([]byte(e.data), &v); err != nil || v.Type != "card.created" || v.CardID != card.ID || v.Actor.Name != "Claude Code" {
		t.Fatalf("event %s", e.data)
	}
	// A program recognizes its own changes by the name it sends.
	agent.head = map[string]string{"Boardie-Client": "mine"}
	h = agent.ok("PATCH", "/api/v1/cards/"+card.ID, map[string]any{"title": "Later"}, nil)
	next(t, stream)
	var a struct {
		Seq    int64
		Events []struct {
			Title, Client string
			Did           []string
		}
	}
	owner.ok("GET", "/api/v1/boards/"+b.Board.ID+"/activity?after="+strconv.FormatInt(b.Seq, 10), nil, &a)
	if len(a.Events) != 2 || strconv.FormatInt(a.Seq, 10) != h.Get("Boardie-Seq") || a.Events[0].Client != "" || a.Events[1].Client != "mine" || a.Events[1].Title != "Later" || a.Events[1].Did[0] != "renamed this card from “Now”" {
		t.Fatalf("activity: %+v", a)
	}
	e.id = h.Get("Boardie-Seq")
	// Other boards are left out, and reconnecting misses nothing.
	owner.ok("PATCH", "/api/v1/boards/"+other.Board.ID, map[string]any{"name": "Elsewhere"}, nil)
	owner.ok("POST", "/api/v1/cards/"+card.ID+"/archive", nil, nil)
	if got := next(t, stream); got.data == "" || got.id == e.id {
		t.Fatalf("got %+v", got)
	}
	again := owner.follow("?after=" + e.id)
	for range 2 {
		next(t, again)
	}
	// What was seen is for the devices of the person, and only a person can say it.
	unseen := "/api/v1/boards/" + b.Board.ID + "/activity"
	owner.ok("GET", unseen+"?unseen=true", nil, &a)
	if len(a.Events) != 2 {
		t.Fatalf("not seen yet: %+v", a)
	}
	owner.fails(422, "GET", unseen+"?unseen=true&after=1", nil)
	owner.fails(422, "GET", unseen+"?unseen=true&before=1", nil)
	agent.fails(403, "POST", unseen+"/seen", map[string]any{"after": 0, "through": a.Seq})
	device, script := owner.follow("?after="+strconv.FormatInt(a.Seq, 10)), agent.follow("?after="+strconv.FormatInt(a.Seq, 10))
	owner.ok("POST", unseen+"/seen", map[string]any{"after": 0, "through": a.Seq}, nil)
	owner.ok("PATCH", "/api/v1/boards/"+b.Board.ID, map[string]any{"name": "Next"}, nil)
	if got := next(t, device); !strings.Contains(got.data, `"type":"activity.seen"`) {
		t.Fatalf("got %+v", got)
	}
	if got := next(t, script); !strings.Contains(got.data, `"type":"board.updated"`) {
		t.Fatalf("got %+v", got)
	}
	owner.ok("GET", unseen+"?unseen=true", nil, &a)
	if len(a.Events) != 0 {
		t.Fatalf("still not seen: %+v", a)
	}
	// A reader from the future, after a backup was restored, starts over.
	if got := next(t, owner.follow("?after=999999")); got.event != "reset" {
		t.Fatalf("got %+v", got)
	}
}

// A page that is still open after an update learns it from the first thing it hears.
func TestLiveUpdatesSayTheVersion(t *testing.T) {
	c := start(t).setUp()
	ctx, stop := context.WithTimeout(context.Background(), 5*time.Second)
	defer stop()
	res, err := c.http.Do(c.request("GET", "/api/v1/events?after=0", nil).WithContext(ctx))
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	lines := bufio.NewScanner(res.Body)
	lines.Scan()
	lines.Scan()
	if got := lines.Text(); !strings.HasPrefix(got, `data: {"seq":`) || !strings.HasSuffix(got, `,"version":"test"}`) {
		t.Fatalf("the first ping said %s, %v", got, lines.Err())
	}
}

func TestBoardsOverTheAPI(t *testing.T) {
	in := start(t)
	c := in.setUp()
	b := c.board("Plans")
	todo, doing := b.Lists[0].ID, b.Lists[1].ID
	id := "0198c0de-0000-7000-8000-000000000001"
	c.ok("POST", "/api/v1/lists/"+todo+"/cards", map[string]any{"id": id, "title": "First", "description": "one"}, nil)
	c.fails(409, "POST", "/api/v1/lists/"+todo+"/cards", map[string]any{"id": id, "title": "Again"})
	c.fails(422, "POST", "/api/v1/lists/"+todo+"/cards", map[string]any{"title": ""})
	c.fails(422, "GET", "/api/v1/cards/not-an-id", nil)
	c.fails(404, "GET", "/api/v1/cards/"+todo, nil)
	c.ok("POST", "/api/v1/cards/"+id+"/move", map[string]any{"listId": doing, "first": true}, nil)
	c.ok("PATCH", "/api/v1/cards/"+id, map[string]any{"description": "two"}, nil)
	c.ok("POST", "/api/v1/cards/"+id+"/comments", map[string]any{"text": "Looks good"}, nil)
	var list, item struct{ ID string }
	c.ok("POST", "/api/v1/cards/"+id+"/checklists", map[string]any{"name": "Steps"}, &list)
	c.ok("POST", "/api/v1/checklists/"+list.ID+"/items", map[string]any{"text": "One"}, &item)
	c.ok("PATCH", "/api/v1/items/"+item.ID, map[string]any{"done": true}, nil)
	var v struct {
		Card struct {
			ListID              string
			ItemsDone, Comments int
		}
		Description string
		History     []struct {
			ID          string
			HasPrevious bool
		}
	}
	c.ok("GET", "/api/v1/cards/"+id, nil, &v)
	if v.Card.ListID != doing || v.Card.ItemsDone != 1 || v.Card.Comments != 1 || v.Description != "two" {
		t.Fatalf("card: %+v", v)
	}
	for _, h := range v.History {
		if h.HasPrevious {
			var d struct{ Text string }
			c.ok("GET", "/api/v1/history/"+h.ID+"/description", nil, &d)
			if d.Text != "one" {
				t.Fatalf("kept %q", d.Text)
			}
			c.ok("POST", "/api/v1/history/"+h.ID+"/restore", nil, nil)
		}
	}
	c.ok("GET", "/api/v1/cards/"+id, nil, &v)
	if v.Description != "one" {
		t.Fatalf("restored %q", v.Description)
	}
	c.fails(409, "DELETE", "/api/v1/cards/"+id, nil) // not archived yet
	c.ok("POST", "/api/v1/cards/"+id+"/archive", nil, nil)
	var arch []struct{ ID, Type string }
	c.ok("GET", "/api/v1/archive?type=card", nil, &arch)
	if len(arch) != 1 || arch[0].ID != id {
		t.Fatalf("archive: %+v", arch)
	}
	c.ok("DELETE", "/api/v1/cards/"+id, nil, nil)
	c.fails(404, "GET", "/api/v1/cards/"+id, nil)
}

// A quiet board must not look like a lost connection because others are busy.
func TestQuietBoardWhileOthersAreBusy(t *testing.T) {
	in := start(t)
	in.app.API.Heartbeat = 200 * time.Millisecond
	owner := in.setUp()
	var quiet, busy struct{ ID string }
	owner.ok("POST", "/api/v1/boards", obj{"name": "Quiet"}, &quiet)
	owner.ok("POST", "/api/v1/boards", obj{"name": "Busy"}, &busy)
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	res, err := owner.http.Do(owner.request("GET", "/api/v1/events?board="+quiet.ID, nil).WithContext(ctx))
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	pings := make(chan bool, 100)
	go func() {
		defer close(pings)
		for lines := bufio.NewScanner(res.Body); lines.Scan(); {
			if lines.Text() == "event: ping" {
				pings <- true
			}
		}
	}()
	for began, i := time.Now(), 0; time.Since(began) < 1500*time.Millisecond; i++ {
		owner.ok("PATCH", "/api/v1/boards/"+busy.ID, obj{"name": "Busy " + strconv.Itoa(i)}, nil)
		time.Sleep(20 * time.Millisecond)
	}
	// One came when it connected.
	if n := len(pings); n < 4 || n > 20 {
		t.Fatalf("got %d signs of life", n)
	}
}
