package app_test

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
)

// TestCodesEverywhere tries every address that takes the ID of a board or card
// with a code, in small letters, and with a code from before. A new address
// has to be added here.
func TestCodesEverywhere(t *testing.T) {
	in := start(t)
	owner := in.setUp()
	bodies := map[string]obj{
		"get-board": nil, "get-activity": nil, "see-activity": {"after": 0, "through": 1}, "update-board": {"color": "plum"}, "move-board": {"first": true}, "create-list": {"name": "More"},
		"archive-board": nil, "restore-board": nil, "delete-board": nil,
		"get-card": nil, "update-card": {"title": "New"}, "show-working": obj{}, "stop-working": nil, "archive-card": nil, "restore-card": nil, "delete-card": nil,
		"move-card": {"after": "-1"}, "get-card-history": nil, "create-checklist": {"name": "Steps"}, "create-comment": {"text": "Hi"},
		"create-link": {"url": "https://example.com", "name": "Page"}, "get-link-title": {"url": "https://example.com"},
		"attach-file": nil, "share-board": {"role": "write"}, "unshare-board": nil,
	}
	var doc struct {
		Paths map[string]map[string]struct{ OperationID string }
	}
	owner.ok("GET", "/api/openapi.json", nil, &doc)
	n := 0
	for path, methods := range doc.Paths {
		path = strings.TrimPrefix(path, "/api/v1")
		kind := strings.Split(path, "/")[1]
		if !strings.HasPrefix(path, "/boards/{id}") && !strings.HasPrefix(path, "/cards/{id}") {
			continue
		}
		for method, op := range methods {
			n++
			body, known := bodies[op.OperationID]
			if !known {
				t.Errorf("%s isn’t tried", op.OperationID)
				continue
			}
			for i := range 3 {
				var b, c struct{ ID, Code string }
				owner.ok("POST", "/api/v1/boards", obj{"name": "Before"}, &b)
				was := b.Code
				owner.ok("PATCH", "/api/v1/boards/"+b.ID, obj{"code": "T" + string(rune('A'+n)) + string(rune('A'+i))}, &b)
				var v struct{ Lists []thing }
				owner.ok("GET", "/api/v1/boards/"+b.ID, nil, &v)
				for range 2 {
					owner.ok("POST", "/api/v1/lists/"+v.Lists[0].ID+"/cards", obj{"title": "Card"}, &c)
				}
				refs := []string{b.Code, strings.ToLower(b.Code), was}
				if op.OperationID == "restore-board" || op.OperationID == "delete-board" {
					owner.ok("POST", "/api/v1/boards/"+b.ID+"/archive", nil, nil)
				}
				if op.OperationID == "restore-card" || op.OperationID == "delete-card" {
					owner.ok("POST", "/api/v1/cards/"+c.ID+"/archive", nil, nil)
				}
				ref := refs[i]
				if kind == "cards" {
					ref += "-2"
				}
				at := "/api/v1" + strings.Replace(path, "{id}", ref, 1)
				if strings.Contains(at, "{person}") {
					var v struct{ Person thing }
					owner.ok("POST", "/api/v1/invites", obj{"name": "Linda " + b.Code}, &v)
					at = strings.Replace(at, "{person}", v.Person.ID, 1)
					if op.OperationID == "unshare-board" {
						owner.ok("PUT", at, obj{"role": "read"}, nil)
					}
				}
				switch op.OperationID {
				case "attach-file":
					if status, a := owner.upload(ref, "", "a.txt", []byte("hello")); status >= 300 || a.CardID != c.ID {
						t.Errorf("%d, the file is on %q", status, a.CardID)
					}
					continue
				case "move-card":
					body = obj{"after": refs[i] + "-1", "listId": v.Lists[0].ID}
				}
				var sent any
				if body != nil {
					sent = body
				}
				status, _, answer := owner.send(strings.ToUpper(method), at, sent)
				if status >= 300 {
					t.Errorf("%s %s: %d %s", method, at, status, answer)
				}
				// Answers have the ID, whatever was asked with.
				if strings.Contains(string(answer), `"cardId":"`+ref) || strings.Contains(string(answer), `"boardId":"`+ref) {
					t.Errorf("%s: %s", at, answer)
				}
			}
		}
	}
	if n != len(bodies) {
		t.Errorf("%d addresses, not %d", n, len(bodies))
	}

	var b struct{ ID, Code string }
	owner.ok("POST", "/api/v1/boards", obj{"name": "Events", "code": "live"}, &b)
	stream := owner.follow("?board=LIVE")
	owner.ok("PATCH", "/api/v1/boards/live", obj{"name": "Still"}, nil)
	var e struct{ BoardID string }
	json.Unmarshal([]byte(next(t, stream).data), &e)
	if e.BoardID != b.ID {
		t.Fatalf("%+v", e)
	}

	// Somebody who isn't signed in can't find out which codes there are.
	stranger := in.from(outside)
	_, _, there := stranger.send("GET", "/b/LIVE", nil)
	_, _, not := stranger.send("GET", "/b/NOPE", nil)
	if !slices.Equal(there, not) {
		t.Error("a page tells whether a board exists")
	}
}
