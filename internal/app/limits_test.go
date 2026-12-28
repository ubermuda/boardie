package app_test

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
)

// tryUntil waits for the moment after which a team without room is measured again.
func tryUntil(t *testing.T, want int, try func() int) {
	t.Helper()
	got := 0
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(20 * time.Millisecond) {
		if got = try(); got == want {
			return
		}
	}
	t.Fatalf("still %d instead of %d", got, want)
}

func (c *client) card() (list, card string) {
	c.in.t.Helper()
	var b struct {
		ID    string
		Lists []thing
	}
	var made thing
	c.ok("POST", "/api/v1/boards", obj{"name": "Files"}, &b)
	c.ok("GET", "/api/v1/boards/"+b.ID, nil, &b)
	c.ok("POST", "/api/v1/lists/"+b.Lists[0].ID+"/cards", obj{"title": "With files"}, &made)
	return b.Lists[0].ID, made.ID
}

func TestFilesOfATeamAreLimited(t *testing.T) {
	var dir string
	in := shared(t, func(c *config.Config) { c.TeamFilesMB, dir = 2, c.Files })
	ann, kim := in.newTeam("Ann"), in.newTeam("Kim")
	list, card := ann.card()
	_, theirs := kim.card()
	part := make([]byte, 500<<10)
	// Many at once. Four fit, whoever comes first.
	var mu sync.Mutex
	var fit []attachment
	var all sync.WaitGroup
	for range 8 {
		all.Go(func() {
			status, a := ann.upload(card, "", "a.bin", part)
			mu.Lock()
			defer mu.Unlock()
			if status == 200 {
				fit = append(fit, a)
			} else if status != 413 {
				t.Error(status)
			}
		})
	}
	all.Wait()
	if len(fit) != 4 {
		t.Fatal(len(fit))
	}
	if n := len(stored(dir)); n != 4 {
		t.Fatalf("%d files are left", n)
	}
	up := func() int { status, _ := ann.upload(card, "", "a.bin", part); return status }
	if up() != 413 {
		t.Fatal("it fits")
	}
	if status, _ := kim.upload(theirs, "", "a.bin", part); status != 200 {
		t.Fatal("another team has its own room", status)
	}
	// Everything else goes on, and there is room again without a file, or without a card.
	ann.ok("PATCH", "/api/v1/cards/"+card, obj{"title": "Still works"}, nil)
	ann.ok("DELETE", "/api/v1/attachments/"+fit[0].ID, nil, nil)
	tryUntil(t, 200, up)
	ann.ok("POST", "/api/v1/cards/"+card+"/archive", nil, nil)
	ann.ok("DELETE", "/api/v1/cards/"+card, nil, nil)
	var made thing
	ann.ok("POST", "/api/v1/lists/"+list+"/cards", obj{"title": "Another"}, &made)
	card = made.ID
	tryUntil(t, 200, up)
	// The trash doesn't grow without an end either, and keeps the last ones.
	for range 12 {
		_, a := ann.upload(card, "", "a.bin", part)
		if a.ID != "" {
			ann.ok("DELETE", "/api/v1/attachments/"+a.ID, nil, nil)
		}
	}
	var trash int64
	filepath.Walk(filepath.Join(dir, "trash"), func(_ string, f os.FileInfo, err error) error {
		if err == nil && !f.IsDir() {
			trash += f.Size()
		}
		return nil
	})
	if trash > 2<<20 || trash < 500<<10 {
		t.Fatal(trash)
	}
}

// Not everything that is saved is in the event about it.
func TestDescriptionsOfNewCardsAreLimited(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.TeamTextMB = 1 })
	ann := in.newTeam("Ann")
	list, _ := ann.card()
	n := 0
	tryUntil(t, 413, func() int {
		if n++; n > 30 {
			t.Fatal("there is no limit")
		}
		status, _, _ := ann.send("POST", "/api/v1/lists/"+list+"/cards", obj{"title": "New", "description": strings.Repeat("a", 40_000)})
		return status
	})
}

func TestTextOfATeamIsLimited(t *testing.T) {
	in := shared(t, func(c *config.Config) { c.TeamTextMB = 1 })
	ann, kim := in.newTeam("Ann"), in.newTeam("Kim")
	bot, _ := in.agent(ann, "Bot")
	list, card := ann.card()
	_, theirs := kim.card()
	long := strings.Repeat("a", 40_000)
	write := func() int {
		status, _, _ := bot.send("POST", "/api/v1/cards/"+card+"/comments", obj{"text": long})
		return status
	}
	n := 0
	for ; write() == 200; n++ {
		if n > 30 {
			t.Fatal("there is no limit")
		}
	}
	if n < 20 {
		t.Fatal(n)
	}
	if m := ann.fails(413, "POST", "/api/v1/lists/"+list+"/cards", obj{"title": "New", "description": long}); !strings.Contains(m, "1 MB of text") {
		t.Fatal(m)
	}
	kim.ok("POST", "/api/v1/cards/"+theirs+"/comments", obj{"text": long}, nil)
	// A batch and MCP have the same limit, and save nothing.
	ann.fails(413, "PATCH", "/api/v1/cards", obj{"cards": []obj{{"cardId": card, "comment": long}}})
	bot.mcp("2025-11-25").fails("1 MB of text", "add_comment", obj{"cardId": card, "text": long})
	// Reading and deleting still work, and so does stopping an agent.
	var agents []struct{ ID string }
	ann.ok("GET", "/api/v1/agents", nil, &agents)
	ann.ok("PATCH", "/api/v1/agents/"+agents[0].ID, obj{"paused": true}, nil)
	ann.ok("PATCH", "/api/v1/agents/"+agents[0].ID, obj{"paused": false}, nil)
	ann.ok("POST", "/api/v1/cards/"+card+"/archive", nil, nil)
	ann.ok("DELETE", "/api/v1/cards/"+card, nil, nil)
	tryUntil(t, 200, func() int {
		status, _, _ := ann.send("POST", "/api/v1/lists/"+list+"/cards", obj{"title": "New", "description": long})
		return status
	})
}
