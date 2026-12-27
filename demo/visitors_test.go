package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

var noon = time.Date(2027, 1, 5, 12, 0, 0, 0, time.UTC)

func with(browser, language string) *http.Request {
	r := httptest.NewRequest("GET", "/api/v1/events", nil)
	r.Header.Set("Fly-Region", "fra")
	r.Header.Set("User-Agent", browser)
	r.Header.Set("Accept-Language", language)
	return r
}

func (v *visitors) visit(address, site string, at time.Time) bool {
	_, counts := v.came(with("Firefox", "en"), address, site, at)
	return counts
}

func (v *visitors) gone(r *http.Request, address string, at time.Time) { v.left(v.who(r, address), at) }

func TestVisitorsWithOneAddress(t *testing.T) {
	v := openVisitors(filepath.Join(t.TempDir(), "visitors.json"))
	for _, r := range []*http.Request{with("Firefox", "en"), with("Chrome", "en"), with("Chrome", "fr"), with("Chrome", "fr")} {
		v.came(r, "192.0.2.1", "", noon)
	}
	v.wrote(with("Chrome", "fr"), "192.0.2.1", noon)
	if d := v.days[0]; d.Visitors != 3 || d.Visits != 3 || d.Wrote != 1 || d.Online != 4 {
		t.Errorf("three browsers, one with two pages: %+v", d)
	}

	// One is away for an hour while the others stay.
	v.gone(with("Firefox", "en"), "192.0.2.1", noon)
	v.came(with("Firefox", "en"), "192.0.2.1", "", noon.Add(time.Hour))
	v.came(with("Chrome", "en"), "192.0.2.1", "", noon.Add(time.Hour))
	if d := v.days[0]; d.Visitors != 3 || d.Visits != 4 {
		t.Errorf("after an hour: %+v", d)
	}

	// Made-up browsers don't count without end, and don't get in the way of other addresses.
	for i := range 60_000 {
		v.came(with(fmt.Sprint("Browser ", i), "en"), "192.0.2.1", "", noon)
	}
	v.visit("192.0.2.2", "", noon)
	if d := v.days[0]; d.Visitors != mostAlike+1 || len(v.today) != mostAlike+1 {
		t.Errorf("%d visitors, %d in memory", d.Visitors, len(v.today))
	}
}

func TestVisitorsOfADay(t *testing.T) {
	v := openVisitors(filepath.Join(t.TempDir(), "visitors.json"))
	v.visit("192.0.2.1", "news.example", noon)
	v.visit("192.0.2.2", "", noon)
	v.gone(with("Firefox", "en"), "192.0.2.1", noon.Add(time.Minute))
	v.visit("192.0.2.1", "news.example", noon.Add(2*time.Minute)) // only connected again
	v.gone(with("Firefox", "en"), "192.0.2.1", noon.Add(3*time.Minute))
	v.visit("192.0.2.1", "", noon.Add(time.Hour))
	v.wrote(with("Firefox", "en"), "192.0.2.1", noon.Add(time.Hour))
	v.wrote(with("Firefox", "en"), "192.0.2.1", noon.Add(time.Hour))
	v.wrote(with("Firefox", "en"), "192.0.2.9", noon) // never opened the board
	want := "{2027-01-05 2 3 1 2 map[fra:3] map[news.example:1 no link, or not said:2]}"
	if got := fmt.Sprint(v.days[0]); got != want {
		t.Errorf("got  %s\nwant %s", got, want)
	}

	// The next day knows nobody, but two pages are still open.
	v.visit("192.0.2.1", "", noon.Add(24*time.Hour))
	if d := v.days[1]; d.Visitors != 1 || d.Online != 3 {
		t.Errorf("the next day: %+v", d)
	}
}

func TestVisitorsAreKeptWithoutAddresses(t *testing.T) {
	path := filepath.Join(t.TempDir(), "visitors.json")
	v := openVisitors(path)
	v.visit("192.0.2.1", "news.example", noon)
	if err := v.save(); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(path)
	if strings.Contains(string(b), "192") {
		t.Errorf("an address is in the file: %s", b)
	}
	v = openVisitors(path)
	v.visit("192.0.2.2", "", noon.Add(time.Minute))
	if len(v.days) != 1 || v.days[0].Visitors != 2 {
		t.Errorf("after a restart: %+v", v.days)
	}
	var out strings.Builder
	if err := show(&out, v.days, 30); err != nil {
		t.Fatal(err)
	}
	for _, s := range []string{"2027-01-05   2 ", "Frankfurt", "news.example"} {
		if !strings.Contains(out.String(), s) {
			t.Errorf("%q is missing in:\n%s", s, out.String())
		}
	}
}

func TestADamagedCountDoesNotStopTheDemo(t *testing.T) {
	path := filepath.Join(t.TempDir(), "visitors.json")
	os.WriteFile(path, []byte(`[{"Day":`), 0o600)
	v := openVisitors(path)
	v.visit("192.0.2.1", "", noon)
	if err := v.save(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path + ".broken"); err != nil {
		t.Error("the damaged file wasn't kept")
	}
}

func TestMadeUpVisitsStaySmall(t *testing.T) {
	path := filepath.Join(t.TempDir(), "visitors.json")
	v := openVisitors(path)
	for i := range 60_000 {
		v.visit(fmt.Sprint("visitor ", i), fmt.Sprintf("%050d.example", i), noon)
	}
	if d := v.days[0]; d.Visitors != mostKnown || len(d.Sites) != mostNames+1 || len(v.today) != mostKnown {
		t.Errorf("%d visitors, %d sites", d.Visitors, len(d.Sites))
	}
	if err := v.save(); err != nil {
		t.Fatal(err)
	}
	if i, _ := os.Stat(path); i.Size() > 4<<10 {
		t.Errorf("one day takes %d bytes", i.Size())
	}
}

func TestWhoCounts(t *testing.T) {
	v := openVisitors(filepath.Join(t.TempDir(), "visitors.json"))
	for header, want := range map[string]bool{
		"User-Agent: Mozilla/5.0 (X11) Firefox/140.0":           true,
		"User-Agent: Mozilla/5.0 (Linux; CUBOT NOTE 20) Chrome": true,
		"User-Agent: Mozilla/5.0 (compatible; Googlebot/2.1)":   false,
		"User-Agent: Mozilla/5.0 HeadlessChrome/140.0":          false,
		"X-Demo-Check: 1": false,
	} {
		r := httptest.NewRequest("GET", "/api/v1/events", nil)
		name, value, _ := strings.Cut(header, ": ")
		r.Header.Set(name, value)
		if _, got := v.came(r, "192.0.2.1", "", noon); got != want {
			t.Errorf("%s: %v", header, got)
		}
	}
}

func TestSite(t *testing.T) {
	for from, want := range map[string]string{
		"":                                    direct,
		"https://demo.boardie.net/b/DEMO":     direct,
		"https://News.Ycombinator.com/item?1": "news.ycombinator.com",
		"https://www.reddit.com:443/r/x":      "reddit.com",
		"android-app://com.reddit.frontpage/": "com.reddit.frontpage",
		"https://\x1b[31m.example/":           direct,
		"https://" + strings.Repeat("a", 90):  direct,
	} {
		r := httptest.NewRequest("GET", "/b/DEMO", nil)
		r.Host = "demo.boardie.net"
		r.Header.Set("Referer", from)
		if got := site(r); got != want {
			t.Errorf("%q: %q, not %q", from, got, want)
		}
	}
}

func TestASecretAddressLeavesOutABrowser(t *testing.T) {
	f, _ := start(t, 10, 1e9)
	if w := ask(f, "GET", "/", ""); len(w.Result().Cookies()) != 0 {
		t.Error("without a secret, the first page leaves people out")
	}
	f.uncounted = "a-long-word"
	if w := ask(f, "GET", "/another-word", ""); strings.Contains(w.Header().Get("Set-Cookie"), uncounted) {
		t.Error("another address leaves people out")
	}
	w := ask(f, "GET", "/a-long-word", "")
	if w.Code != http.StatusOK || !strings.Contains(w.Header().Get("Set-Cookie"), uncounted+"=1") {
		t.Fatalf("the secret address: got %d, %v", w.Code, w.Header())
	}

	v := openVisitors(filepath.Join(t.TempDir(), "visitors.json"))
	mine := with("Firefox", "en")
	mine.AddCookie(w.Result().Cookies()[0])
	if _, counts := v.came(mine, "192.0.2.1", "", noon); counts || len(v.days) != 0 {
		t.Errorf("a browser that was left out counts: %+v", v.days)
	}
	v.visit("192.0.2.1", "", noon)
	v.wrote(mine, "192.0.2.1", noon)
	if d := v.days[0]; d.Visitors != 1 || d.Wrote != 0 {
		t.Errorf("next to one that counts: %+v", d)
	}
}
