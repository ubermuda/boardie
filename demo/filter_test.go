package main

import (
	"bufio"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"golang.org/x/time/rate"
)

// start returns a filter in front of a server that only repeats what it got.
func start(t *testing.T, visitors int, maxTraffic float64) (*filter, *string) {
	t.Helper()
	var got string
	behind := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		got = r.Method + " " + r.URL.RequestURI() + " " + r.Header.Get("Authorization") + r.Header.Get("Cookie") + " " + string(b)
		w.Header().Set("Content-Type", "text/html")
		io.WriteString(w, `<head><meta property="og:image" content="http://`+inside+`/icon-maskable-512.png"></head><body>{"person":{"name":"Boardie"}}</body>`)
	}))
	t.Cleanup(behind.Close)
	used, err := openTraffic(filepath.Join(t.TempDir(), "traffic.json"), maxTraffic*float64(high))
	if err != nil {
		t.Fatal(err)
	}
	ready := make(chan struct{})
	close(ready)
	b := &boardie{key: "visitors", ready: ready, code: "DEMO", everybody: []byte(`{"name":"Boardie"}`)}
	for _, n := range []string{"1", "2", "3"} {
		b.people = append(b.people, &guest{name: "Bird " + n, id: "id" + n, session: "session=" + n, me: []byte(`{"name":"Bird ` + n + `"}`)})
	}
	b.owner.Transport = redirect(strings.TrimPrefix(behind.URL, "http://"))
	f := newFilter(b, used, openVisitors(filepath.Join(t.TempDir(), "visitors.json")), visitors)
	f.proxy.Transport = redirect(strings.TrimPrefix(behind.URL, "http://"))
	return f, &got
}

// redirect sends everything to another address.
type redirect string

func (to redirect) RoundTrip(r *http.Request) (*http.Response, error) {
	r.URL.Host = string(to)
	return http.DefaultTransport.RoundTrip(r)
}

func ask(f http.Handler, method, path, body string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	f.ServeHTTP(w, httptest.NewRequest(method, path, strings.NewReader(body)))
	return w
}

func TestOnlyCardsCanChange(t *testing.T) {
	for _, c := range []struct {
		method, path string
		want         int
	}{
		{"GET", "/b/DEMO", 200},
		{"HEAD", "/b/DEMO", 200},
		{"GET", "/api/v1/boards/DEMO", 200},
		{"POST", "/api/v1/lists/1/cards", 200},
		{"POST", "/api/v1/cards/1/move", 200},
		{"PATCH", "/api/v1/cards/1", 200},
		{"GET", "/icon-maskable-512.png", 200},
		{"GET", "/licenses.txt", 200},
		{"GET", "/favicon.png", 200},
		{"GET", "/", 302},
		{"GET", "/DEMO", 302},
		{"GET", "/settings", 302},
		{"GET", "/setup", 302},
		{"POST", "/api/v1/agents", 403},
		{"POST", "/api/v1/setup", 403},
		{"PATCH", "/api/v1/agents/1", 403},
		{"DELETE", "/api/v1/agents/1", 403},
		{"POST", "/api/v1/password", 403},
		{"POST", "/api/v1/password/forgot", 403},
		{"POST", "/api/v1/password/reset", 403},
		{"POST", "/api/v1/session", 403},
		{"PATCH", "/api/v1/settings/sign-in", 403},
		{"POST", "/api/v1/boards", 403},
		{"PATCH", "/api/v1/boards/DEMO", 403},
		{"DELETE", "/api/v1/boards/DEMO", 403},
		{"POST", "/api/v1/boards/DEMO/lists", 403},
		{"PATCH", "/api/v1/lists/1", 403},
		{"POST", "/api/v1/cards/1/attachments", 403},
		{"DELETE", "/api/v1/cards/1", 403},
		{"GET", "/api/v1/cards", 403},
		{"PATCH", "/api/v1/cards", 403},
		{"PATCH", "/api/v1/cards/", 403},
		{"GET", "/api/v1/boards/../agents", 403},
		{"POST", "/mcp", 403},
		{"POST", "/oauth/register", 403},
	} {
		f, got := start(t, 10, 1e9)
		w := ask(f, c.method, c.path, `{"title":"Fine"}`)
		if w.Code != c.want {
			t.Errorf("%s %s: got %d, want %d", c.method, c.path, w.Code, c.want)
		}
		if passed := *got != ""; passed != (c.want == 200) {
			t.Errorf("%s %s: reached Boardie: %v", c.method, c.path, passed)
		}
		as := " session="
		if c.method == "GET" || c.method == "HEAD" {
			as = " Bearer visitors "
		}
		if *got != "" && !strings.Contains(*got, as) {
			t.Errorf("%s %s: not sent as a visitor: %s", c.method, c.path, *got)
		}
	}
}

// The server in Zig would read these as texts.
func TestListsOfNumbers(t *testing.T) {
	for _, body := range []string{`{"title":[104,116,116,112]}`, `{"title":["a",1]}`, `{"a":{"text":[[1]]}}`} {
		f, got := start(t, 10, 1e9)
		if w := ask(f, "POST", "/api/v1/lists/1/cards", body); w.Code != 422 || *got != "" {
			t.Errorf("%s: got %d", body, w.Code)
		}
	}
}

func TestTexts(t *testing.T) {
	for text, want := range map[string]int{
		`Buy 1/2 a bag: "soil"`:    200,
		"https://example.com":      422,
		"www.example.com":          422,
		"[here](x)":                422,
		"[here]: x":                422,
		"<a href=x>":               422,
		"me@example.com":           422,
		"<http:example.com>":       422,
		"<HTTPS:example.com>":      422,
		"<mailto:me>":              422,
		"<tel:123>":                422,
		"[here](http:example.com)": 422,
		"Hotel: book by 10:30":     200,
		strings.Repeat("é", 2000):  200,
		strings.Repeat("a", 2001):  422,
		strings.Repeat("a", 9000):  413,
	} {
		f, _ := start(t, 10, 1e9)
		body := `{"title":"` + strings.ReplaceAll(text, `"`, `\"`) + `"}`
		if w := ask(f, "PATCH", "/api/v1/cards/1", body); w.Code != want {
			t.Errorf("%.30s: got %d, want %d", text, w.Code, want)
		}
	}
	f, _ := start(t, 10, 1e9)
	if w := ask(f, "PATCH", "/api/v1/cards/1", `{"title":"h\u0074tp:\/\/example.com"}`); w.Code != 422 {
		t.Errorf("a link written another way: got %d", w.Code)
	}
}

func TestPeopleAreNotManaged(t *testing.T) {
	f, got := start(t, 10, 1e9)
	if w := ask(f, "GET", "/api/v1/agents", ""); w.Code != 200 || w.Body.String() != "[]" || *got != "" {
		t.Errorf("the agents: got %d, %s", w.Code, w.Body)
	}
	for _, call := range []string{"GET /people", "PATCH /me", "PUT /me/picture", "POST /me/picture/gravatar", "POST /invites", "POST /invites/1/join", "PUT /boards/1/people/2", "GET /people/1/picture/2", "DELETE /session", "GET /me/export", "GET /me/leaving", "POST /me/delete"} {
		method, path, _ := strings.Cut(call, " ")
		if w := ask(f, method, "/api/v1"+path, "{}"); w.Code != 403 || *got != "" {
			t.Errorf("%s: got %d", call, w.Code)
		}
	}
}

func TestPieces(t *testing.T) {
	for _, name := range []string{"replace", "Replace"} {
		f, got := start(t, 10, 1e9)
		if w := ask(f, "PATCH", "/api/v1/cards/1", `{"`+name+`":[{"old":"a","new":"b"}]}`); w.Code != 422 || *got != "" {
			t.Errorf("a piece of a description, as %s: got %d", name, w.Code)
		}
	}
	f, got := start(t, 10, 1e9)
	ask(f, "GET", "/api/v1/boards/DEMO?include=descriptions,comments", "")
	if !strings.HasPrefix(*got, "GET /api/v1/boards/DEMO ") {
		t.Errorf("a board with all its texts: %s", *got)
	}
}

func TestLimits(t *testing.T) {
	f, _ := start(t, 10, 1e9)
	codes := map[int]int{}
	for range 40 {
		codes[ask(f, "PATCH", "/api/v1/cards/1", `{"title":"Fine"}`).Code]++
	}
	if codes[200] < 20 || codes[200] > 22 || codes[429] == 0 {
		t.Errorf("many changes at once: %v", codes)
	}

	f, _ = start(t, 1, 1e9)
	if !f.enter(f.place("somebody")) || f.enter(f.place("somebody else")) {
		t.Error("more visitors than allowed")
	}
	if w := ask(f, "GET", "/b/DEMO", ""); w.Code != 503 || !strings.Contains(w.Body.String(), "full") {
		t.Errorf("a full demo: got %d", w.Code)
	}

	f, got := start(t, 10, overhead)
	ask(f, "GET", "/b/DEMO", "")
	*got = ""
	if w := ask(f, "GET", "/b/DEMO", ""); w.Code != 503 || *got != "" {
		t.Errorf("after the traffic of a month: got %d", w.Code)
	}
}

func TestOneAddressCantUseUpTheMonth(t *testing.T) {
	f, got := start(t, 10, 1e6)
	from := func(address, path string) (w *httptest.ResponseRecorder, closed bool) {
		w = httptest.NewRecorder()
		r := httptest.NewRequest("GET", path, nil)
		r.Header.Set("Fly-Client-IP", address)
		defer func() { closed = recover() == http.ErrAbortHandler }()
		f.ServeHTTP(w, r)
		return w, false
	}
	n := 0
	for ; n < 50; n++ {
		if w, _ := from("203.0.113.1", "/b/DEMO"); w.Code != 200 {
			break
		}
	}
	if n == 0 || n > 20 { // each is over 500 bytes, and one address gets 10,000
		t.Fatalf("stopped after %d", n)
	}
	*got = ""
	if w, _ := from("203.0.113.1", "/b/DEMO"); w.Code != 503 || !strings.Contains(w.Body.String(), "tomorrow") || w.Header().Get("Connection") != "close" || *got != "" {
		t.Errorf("a page: %d %q", w.Code, w.Body)
	}
	if w, _ := from("203.0.113.1", "/api/v1/session"); w.Code != 429 {
		t.Errorf("a call: %d", w.Code)
	}
	if w, _ := from("203.0.113.2", "/b/DEMO"); w.Code != 200 {
		t.Errorf("somebody else: %d", w.Code)
	}
	// Whoever goes on gets no answer any more, which costs next to nothing.
	before, ended := f.used.sent(), 0
	for range 100 {
		if _, closed := from("203.0.113.1", "/b/DEMO"); closed {
			ended++
		}
	}
	if ended < 75 || f.used.sent()-before > 40_000 {
		t.Errorf("%d of 100 ended without an answer, %d bytes", ended, f.used.sent()-before)
	}
	f.shares.day = "2026-01-01"
	if w, _ := from("203.0.113.1", "/api/v1/session"); w.Code != 200 {
		t.Errorf("the next day: %d", w.Code)
	}
}

func TestPageSaysItIsADemo(t *testing.T) {
	f, _ := start(t, 10, 1e9)
	w := ask(f, "GET", "/b/DEMO", "")
	if b := w.Body.String(); !strings.Contains(b, "/demo.css") || !strings.Contains(b, "/demo.js") || !strings.Contains(b, source) {
		t.Errorf("the page lacks the style, the script, or the link: %s", b)
	}
	if b := w.Body.String(); !strings.Contains(b, `content="https://example.com/icon-maskable-512.png"`) {
		t.Errorf("the picture for links has another address: %s", b)
	}
	if !strings.Contains(w.Header().Get("X-Robots-Tag"), "noindex") {
		t.Error("search engines may list it")
	}
}

func TestLongTextsAreLimited(t *testing.T) {
	f, _ := start(t, 10, 1e9)
	f.writes = rate.NewLimiter(rate.Inf, 1)
	long, codes := `{"text":"`+strings.Repeat("é", 2000)+`"}`, map[int]int{}
	for i := range 300 {
		r := httptest.NewRequest("PATCH", "/api/v1/comments/1", strings.NewReader(long))
		r.Header.Set("Fly-Client-IP", "10.0."+strconv.Itoa(i)+".1")
		w := httptest.NewRecorder()
		f.ServeHTTP(w, r)
		codes[w.Code]++
	}
	if n := mostText / len(long); codes[200] != n || codes[409] != 300-n {
		t.Errorf("got %v", codes)
	}
	if w := ask(f, "PATCH", "/api/v1/cards/1", `{"title":"Short"}`); w.Code != 200 {
		t.Errorf("a short text: got %d", w.Code)
	}
	f.forget()
	if w := ask(f, "PATCH", "/api/v1/comments/1", long); w.Code != 200 {
		t.Errorf("after the reset: got %d", w.Code)
	}
}

func TestOtherNamesLeadToTheDemo(t *testing.T) {
	f, got := start(t, 10, 1e9)
	f.home, f.also = "https://demo.example/b/DEMO", []string{"example.net", "www.example.net"}
	for host, want := range map[string]string{"example.net": f.home, "WWW.example.net": f.home, "demo.example": "/b/DEMO", "example.net.example": "/b/DEMO"} {
		r, w := httptest.NewRequest("GET", "/", nil), httptest.NewRecorder()
		r.Host = host
		f.ServeHTTP(w, r)
		if w.Code != 302 || w.Header().Get("Location") != want || *got != "" {
			t.Errorf("%s: %d to %s", host, w.Code, w.Header().Get("Location"))
		}
	}
}

func TestReadingDoesNotWaitForABody(t *testing.T) {
	f, _ := start(t, 10, 1e9)
	s := httptest.NewServer(f)
	defer s.Close()
	for _, head := range []string{
		"GET /b/DEMO HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\n",
		"HEAD /b/DEMO HTTP/1.1\r\nHost: x\r\nContent-Length: 100\r\n\r\n",
		"GET /api/v1/boards/DEMO HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nab",
		"GET /api/v1/archive HTTP/1.1\r\nHost: x\r\nExpect: 100-continue\r\nContent-Length: 100\r\n\r\n",
	} {
		c, err := net.Dial("tcp", s.Listener.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		io.WriteString(c, head)
		c.SetReadDeadline(time.Now().Add(3 * time.Second))
		if line, err := bufio.NewReader(c).ReadString('\n'); err != nil || !strings.HasPrefix(line, "HTTP/1.1 ") || strings.Contains(line, " 100 ") {
			t.Errorf("%q, %v for %q", line, err, head)
		}
		c.Close()
	}
}
