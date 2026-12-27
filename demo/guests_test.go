package main

import (
	"compress/gzip"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// browse asks for a page or something else as a browser, which keeps its cookie.
func browse(t *testing.T, f http.Handler, path string, jar *[]*http.Cookie, encoding string) string {
	t.Helper()
	r, w := httptest.NewRequest("GET", path, nil), httptest.NewRecorder()
	r.Header.Set("Accept-Encoding", encoding)
	for _, c := range *jar {
		r.AddCookie(c)
	}
	f.ServeHTTP(w, r)
	if c := w.Result().Cookies(); len(c) > 0 {
		*jar = c
	}
	body := io.Reader(w.Body)
	if w.Header().Get("Content-Encoding") == "gzip" {
		z, err := gzip.NewReader(body)
		if err != nil {
			t.Fatal(err)
		}
		body = z
	}
	b, err := io.ReadAll(body) // checks the sum at the end too
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func nameIn(page string) string {
	_, s, _ := strings.Cut(page, "</span><b>")
	s, _, _ = strings.Cut(s, "</b>")
	return s
}

func TestEverybodyHasAName(t *testing.T) {
	f, got := start(t, 10, 1e9)
	var a, b, none []*http.Cookie
	page := browse(t, f, "/b/DEMO", &a, "gzip")
	first := nameIn(page)
	if first == "" || !strings.Contains(page, `{"person":{"name":"`+first+`"}}`) || strings.Contains(page, "\x00") {
		t.Fatalf("the page: %q", page)
	}
	browse(t, f, "/api/v1/session", &a, "gzip") // the browser has shown its cookie
	if s := browse(t, f, "/b/DEMO", &a, ""); s != page {
		t.Errorf("without compression it is another page:\n%s\n%s", s, page)
	}
	second := nameIn(browse(t, f, "/b/DEMO", &b, "gzip"))
	if second == first {
		t.Error("two devices that are alike got one name")
	}
	browse(t, f, "/api/v1/session", &b, "gzip")

	// Without cookies, a page and what it asks for still go together.
	third := nameIn(browse(t, f, "/b/DEMO", &none, "gzip"))
	none = nil
	if s := browse(t, f, "/api/v1/session", &none, ""); !strings.Contains(s, `"`+third+`"`) {
		t.Errorf("%s became %s", third, s)
	}

	r := httptest.NewRequest("PATCH", "/api/v1/cards/1", strings.NewReader(`{"title":"Fine"}`))
	r.Header.Set("Cookie", "session=stolen; demo="+a[0].Value)
	r.Header.Set("Authorization", "Bearer made up")
	r.Header.Set("X-Forwarded-For", "192.0.2.1")
	f.ServeHTTP(httptest.NewRecorder(), r)
	if want := " session=" + strings.TrimPrefix(first, "Bird ") + " "; !strings.Contains(*got, want) {
		t.Errorf("a change by %s: %s", first, *got)
	}
}

func TestNamesGoToWhoIsNew(t *testing.T) {
	f, _ := start(t, 10, 1e9)
	g, now := f.guests, time.Now()
	from := func(address, token string) *http.Request {
		r := httptest.NewRequest("GET", "/b/DEMO", nil)
		r.AddCookie(&http.Cookie{Name: cookie, Value: token})
		return r
	}
	who := func(address, token string, after int) *guest {
		return g.who(from(address, token), address, true, now.Add(time.Duration(after)*time.Second))
	}
	a, b, c := who("a", "", 0), who("b", "", 1), who("c", "", 2)
	if a == b || b == c || a == c {
		t.Fatal("a name was given twice")
	}
	old := a.token
	g.opened(a)
	if d := who("d", "", 3); d != b {
		t.Error("the new one didn't get the name of who has been away the longest, with no page open")
	}
	if who("a", old, 4) != a {
		t.Error("somebody with an open page lost their name")
	}
	g.opened(b)
	g.opened(c)
	if e := who("e", "", 5); e == nil || a.token != old {
		t.Error("with a page open for every name, one should be shared")
	}
	g.closed(a, now.Add(6*time.Second))
	who("f", "", 7)
	who("g", "", 8)
	if a.token == old {
		t.Error("the old token still works for somebody else's name")
	}
}

func TestOnTheBoardBeforeAChange(t *testing.T) {
	f, _ := start(t, 10, 1e9)
	calls := 0
	to := f.b.owner.Transport
	f.b.owner.Transport = roundTrip(func(r *http.Request) (*http.Response, error) { calls++; return to.RoundTrip(r) })
	for range 3 {
		ask(f, "PATCH", "/api/v1/cards/1", `{"title":"Fine"}`)
	}
	if calls != 1 {
		t.Errorf("put on the board %d times", calls)
	}
	f.guests.back()
	ask(f, "PATCH", "/api/v1/cards/1", `{"title":"Fine"}`)
	if calls != 2 {
		t.Errorf("after the reset: %d times", calls)
	}
}

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestNamesAreDifferent(t *testing.T) {
	seen := map[string]bool{}
	for _, m := range moods {
		for _, b := range birds {
			seen[m+" "+b] = true
		}
	}
	if len(seen) != 1000 {
		t.Errorf("%d names", len(seen))
	}
}
