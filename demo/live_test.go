package main

import (
	"bufio"
	"compress/gzip"
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"
)

// hearing starts a demo that has heard of the events 11 and 12 on a board that started at 10.
func hearing(t *testing.T) (*filter, string) {
	t.Helper()
	f, _ := start(t, 3, 1e9)
	f.live.hello([]byte(`{"seq":10,"version":"1.2.3"}`))
	for _, seq := range []int64{11, 12} {
		f.live.change(message(seq, eventText(seq)))
	}
	srv := httptest.NewServer(f)
	t.Cleanup(srv.Close)
	return f, srv.URL
}

func eventText(seq int64) string {
	return "event: change\nid: " + strconv.FormatInt(seq, 10) + "\ndata: {}\n\n"
}

// listen returns what a visitor hears, message by message.
func listen(t *testing.T, url, after, encoding string) func() string {
	t.Helper()
	req, _ := http.NewRequest("GET", url+"/api/v1/events?after="+after, nil)
	req.Header.Set("Accept-Encoding", encoding)
	res, err := http.DefaultTransport.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { res.Body.Close() })
	if res.StatusCode != 200 || res.Header.Get("Content-Encoding") != strings.TrimPrefix(encoding, "identity") {
		t.Fatalf("got %d, compressed as %q", res.StatusCode, res.Header.Get("Content-Encoding"))
	}
	body := io.Reader(res.Body)
	if encoding == "gzip" {
		if body, err = gzip.NewReader(body); err != nil {
			t.Fatal(err)
		}
	}
	in, heard := bufio.NewReader(body), make(chan string)
	go func() {
		defer close(heard)
		for text := ""; ; {
			l, err := in.ReadString('\n')
			if err != nil {
				return
			}
			if text += l; l == "\n" {
				heard <- text
				text = ""
			}
		}
	}()
	return func() string {
		select {
		case s := <-heard:
			return s
		case <-time.After(3 * time.Second):
			return "nothing"
		}
	}
}

func TestEverybodyHearsTheSame(t *testing.T) {
	f, url := hearing(t)
	const hello = "event: ping\ndata: {\"seq\":12,\"version\":\"1.2.3\"}\n\n"
	small, plain := listen(t, url, "12", "gzip"), listen(t, url, "11", "identity")
	for name, got := range map[string][2]string{
		"first":  {small(), hello},
		"first ": {plain(), hello},
		"missed": {plain(), eventText(12)},
	} {
		if got[0] != got[1] {
			t.Errorf("%s: got %q, want %q", name, got[0], got[1])
		}
	}
	f.live.change(message(13, eventText(13)))
	f.live.back()
	for _, next := range []func() string{small, plain} {
		if got := next(); got != eventText(13) {
			t.Errorf("a change: got %q", got)
		}
		if got := next(); got != "event: reset\ndata: {\"seq\":10}\n\n" {
			t.Errorf("the board is back: got %q", got)
		}
	}
	// This one was away, and knows more than there is now.
	late := listen(t, url, "13", "identity")
	late()
	if got := late(); got != "event: reset\ndata: {\"seq\":10}\n\n" {
		t.Errorf("from before the board was put back: got %q", got)
	}
}

func TestWhoLeavesMakesRoom(t *testing.T) {
	f, url := hearing(t)
	open := func() int { f.mu.Lock(); defer f.mu.Unlock(); return f.open }
	res, err := http.Get(url + "/api/v1/events?after=12")
	if err != nil {
		t.Fatal(err)
	}
	if open() != 1 {
		t.Errorf("%d open", open())
	}
	res.Body.Close()
	for end := time.Now().Add(3 * time.Second); open() > 0; time.Sleep(5 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("a visitor who left still counts")
		}
	}
}

func TestAnswersAreKeptUntilAChange(t *testing.T) {
	f, got := start(t, 10, 1e9)
	asked := func(path string) bool { *got = ""; ask(f, "GET", path, ""); return *got != "" }
	if !asked("/api/v1/boards/DEMO") || asked("/api/v1/boards/DEMO") {
		t.Error("the same board should be asked for once")
	}
	ask(f, "PATCH", "/api/v1/cards/1", `{"title":"New"}`)
	if !asked("/api/v1/boards/DEMO") {
		t.Error("an old board after a change")
	}
	f.live.change(message(1, eventText(1)))
	if !asked("/api/v1/boards/DEMO") {
		t.Error("an old board after an event")
	}
}

func TestPrices(t *testing.T) {
	r := httptest.NewRequest("GET", "/", nil)
	if priceFor(r) != high {
		t.Error("an unknown region should count as the most expensive")
	}
	r.Header.Set("Fly-Region", "fra")
	if priceFor(r) != low {
		t.Error("Frankfurt is among the cheapest")
	}
}

func TestNobodyFollowsWhenTheMonthIsUsedUp(t *testing.T) {
	f, url := hearing(t)
	next := listen(t, url, "12", "identity")
	next()
	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	go f.live.watchTraffic(ctx)
	f.used.add(2e9, high)
	if got := next(); got != "" {
		t.Errorf("got %q", got)
	}
}

func TestWhoMissedMuchLoadsTheBoardAgain(t *testing.T) {
	f, url := hearing(t)
	f.live.change(message(13, "data: "+strings.Repeat("a", mostMissed)+"\n\n"))
	late := listen(t, url, "12", "identity")
	late()
	if got := late(); got != "event: reset\ndata: {\"seq\":13}\n\n" {
		t.Errorf("got %.60q", got)
	}
}

func TestSomebodyNewComesWithTheirChange(t *testing.T) {
	f, _ := start(t, 3, 1e9)
	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	sent := make(chan string)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		for {
			select {
			case s := <-sent:
				io.WriteString(w, s)
				w.(http.Flusher).Flush()
			case <-ctx.Done():
				return
			}
		}
	}))
	defer srv.Close()
	defer stop()
	was := http.DefaultClient.Transport
	http.DefaultClient.Transport = redirect(strings.TrimPrefix(srv.URL, "http://"))
	defer func() { http.DefaultClient.Transport = was }()
	go f.live.follow(ctx)
	sent <- "event: ping\ndata: {\"seq\":10,\"version\":\"1.2.3\"}\n\n"
	sent <- "event: change\nid: 11\ndata: {\"type\":\"board.shared\"}\n\n"
	for end := time.Now().Add(3 * time.Second); f.live.newest() != 11 && time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
	}
	f.live.mu.Lock()
	if f.live.last != 11 || len(f.live.recent) != 0 {
		t.Errorf("after somebody new: %d, %d messages", f.live.last, len(f.live.recent))
	}
	f.live.mu.Unlock()
	sent <- "event: change\nid: 12\ndata: {\"type\":\"card.created\"}\n\n"
	for end := time.Now().Add(3 * time.Second); f.live.newest() != 12 && time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
	}
	f.live.mu.Lock()
	defer f.live.mu.Unlock()
	if len(f.live.recent) != 1 || !strings.Contains(string(f.live.recent[0].plain), "board.shared") || !strings.Contains(string(f.live.recent[0].plain), "card.created") {
		t.Errorf("not in one message: %v", f.live.recent)
	}
}
