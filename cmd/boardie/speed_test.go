package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/cookiejar"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/postgres/pgtest"
)

const (
	mostTime   = 50 * time.Millisecond
	mostMemory = 100 << 10 // KB
)

// TestSpeedAndMemory runs the real program with a board of 1,000 cards, and
// fails when it answers too slowly or uses too much memory.
func TestSpeedAndMemory(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "boardie")
	if out, err := exec.Command("go", "build", "-o", bin, ".").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := l.Addr().String()
	l.Close()
	base := "http://" + addr
	cmd := exec.CommandContext(t.Context(), bin)
	cmd.Env = append(os.Environ(), "BOARDIE_URL="+base, "BOARDIE_LISTEN="+addr, "BOARDIE_DATABASE_URL="+pgtest.URL(t), "BOARDIE_FILES="+t.TempDir(), "BOARDIE_REQUESTS_PER_MINUTE=1000000")
	var log bytes.Buffer
	cmd.Stdout, cmd.Stderr = &log, &log
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cmd.Process.Signal(os.Interrupt)
		cmd.Wait()
		if t.Failed() {
			t.Log(log.String())
		}
	})

	jar, _ := cookiejar.New(nil)
	c := &http.Client{Jar: jar, Timeout: 10 * time.Second}
	send := func(method, path string, body, into any) {
		t.Helper()
		b, _ := json.Marshal(body)
		req, _ := http.NewRequestWithContext(context.Background(), method, base+path, bytes.NewReader(b))
		req.Header.Set("Content-Type", "application/json")
		res, err := c.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		out, _ := io.ReadAll(res.Body)
		if res.StatusCode >= 300 {
			t.Fatalf("%s %s: %d %s", method, path, res.StatusCode, out)
		}
		if into != nil {
			json.Unmarshal(out, into)
		}
	}
	for i := 0; ; i++ {
		if res, err := c.Get(base + "/healthz"); err == nil {
			res.Body.Close()
			break
		}
		if i > 200 {
			t.Fatal("the server didn’t start")
		}
		time.Sleep(50 * time.Millisecond)
	}

	type thing struct{ ID string }
	send("POST", "/api/v1/setup", map[string]any{"email": "sam@example.com", "password": "correct horse battery"}, nil)
	var b struct {
		Board thing
		Lists []thing
		Cards []thing
	}
	var made thing
	send("POST", "/api/v1/boards", map[string]any{"name": "Large", "lists": []string{"1", "2", "3", "4", "5"}}, &made)
	board := "/api/v1/boards/" + made.ID
	send("GET", board, nil, &b)
	for i := range 1000 {
		send("POST", "/api/v1/lists/"+b.Lists[i%5].ID+"/cards", map[string]any{"title": fmt.Sprintf("Card %d with a title of a normal length", i)}, nil)
	}
	send("GET", board, nil, &b)
	if len(b.Cards) != 1000 {
		t.Fatalf("%d cards", len(b.Cards))
	}

	measure := func(what string, fn func(i int)) {
		t.Helper()
		all := make([]time.Duration, 40)
		for i := range all {
			at := time.Now()
			fn(i)
			all[i] = time.Since(at)
		}
		slices.Sort(all)
		median, slow := all[20], all[37]
		t.Logf("%-32s median %5.1f ms, slowest but two %5.1f ms", what, ms(median), ms(slow))
		if median > mostTime {
			t.Errorf("%s takes %.0f ms, more than %.0f", what, ms(median), ms(mostTime))
		}
	}
	measure("opening a board of 1,000 cards", func(int) { send("GET", board, nil, nil) })
	measure("its page", func(int) { send("GET", "/b/"+made.ID, nil, nil) })
	measure("the list of boards", func(int) { send("GET", "/api/v1/boards", nil, nil) })
	measure("opening a card", func(i int) { send("GET", "/api/v1/cards/"+b.Cards[i].ID, nil, nil) })
	measure("moving a card", func(i int) {
		send("POST", "/api/v1/cards/"+b.Cards[i*7].ID+"/move", map[string]any{"listId": b.Lists[i%5].ID, "first": true}, nil)
	})
	measure("adding a card", func(i int) {
		send("POST", "/api/v1/lists/"+b.Lists[i%5].ID+"/cards", map[string]any{"title": "One more"}, nil)
	})

	// Idle, right after all that work.
	time.Sleep(time.Second)
	status, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", cmd.Process.Pid))
	if err != nil {
		t.Skip("memory can only be read on Linux")
	}
	kb, _ := strconv.Atoi(string(regexp.MustCompile(`VmRSS:\s+(\d+)`).FindSubmatch(status)[1]))
	t.Logf("memory: %d MB", kb>>10)
	if kb > mostMemory {
		t.Errorf("uses %d MB of memory, more than %d", kb>>10, mostMemory>>10)
	}
}

func ms(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }
