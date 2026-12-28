package admin

import (
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/access"
	"github.com/ubermuda/boardie/internal/app"
	"github.com/ubermuda/boardie/internal/boards"
	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/database/dbtest"
)

const secret = "zebra"

type page struct {
	t   *testing.T
	app *app.App
	h   http.Handler
}

func open(t *testing.T, change ...func(*config.Config)) *page {
	t.Helper()
	c := config.Config{URL: "http://localhost:1", Database: dbtest.URL(t), Files: t.TempDir(), MaxUploadMB: 5, RequestsLimit: 100, Teams: true, TeamFilesMB: 500, TeamTextMB: 100,
		SMTP: config.SMTP{Host: "127.0.0.1", Port: 1, From: "boardie@example.com"}}
	for _, fn := range change {
		fn(&c)
	}
	if err := c.Finish(); err != nil {
		t.Fatal(err)
	}
	a, err := app.New(t.Context(), c, "test")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(a.Close)
	s, err := New(a, []string{"admin.example.com"})
	if err != nil {
		t.Fatal(err)
	}
	return &page{t, a, s.Handler()}
}

func (p *page) send(method, path string, form url.Values, change ...func(*http.Request)) (int, string) {
	p.t.Helper()
	r := httptest.NewRequest(method, "http://localhost:8099"+path, strings.NewReader(form.Encode()))
	r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	for _, fn := range change {
		fn(r)
	}
	w := httptest.NewRecorder()
	p.h.ServeHTTP(w, r)
	b, _ := io.ReadAll(w.Body)
	return w.Code, string(b)
}

func (p *page) has(path string, all ...string) string {
	p.t.Helper()
	status, text := p.send("GET", path, nil)
	if status != 200 {
		p.t.Fatalf("%s: %d %s", path, status, text)
	}
	for _, s := range all {
		if !strings.Contains(text, s) {
			p.t.Fatalf("%s has no %q: %s", path, s, text)
		}
	}
	return text
}

// team makes one whose owner came in, with something on a board.
func (p *page) team(name string) access.Person {
	p.t.Helper()
	ctx := p.t.Context()
	o, _, err := p.app.Access.AddTeam(ctx, name)
	if err != nil {
		p.t.Fatal(err)
	}
	now := core.Now()
	o.Email, o.PasswordHash = strings.ToLower(name)+"@example.com", "hash"
	if err := p.app.DB.UpdatePerson(ctx, o); err != nil {
		p.t.Fatal(err)
	}
	if err := p.app.DB.TouchPerson(ctx, o.ID, now); err != nil {
		p.t.Fatal(err)
	}
	as := core.WithActor(ctx, o.Actor())
	if _, err := p.app.Boards.CreateBoard(as, boards.NewBoard{Name: secret + " plans"}); err != nil {
		p.t.Fatal(err)
	}
	if _, _, err := p.app.Access.Invite(as, name+"’s friend", ""); err != nil {
		p.t.Fatal(err)
	}
	return o
}

func TestPages(t *testing.T) {
	p := open(t)
	p.has("/", "No limit on seats")
	p.has("/teams", "There are no teams yet")
	if status, _ := p.send("POST", "/seats", url.Values{"seats": {"10"}}); status != 303 {
		t.Fatal(status)
	}
	p.send("POST", "/seats", url.Values{"seats": {"5"}})
	linda, omar := p.team("Linda"), p.team("<b>Omar")
	if _, _, err := p.app.Access.AddTeam(t.Context(), "Kei"); err != nil {
		t.Fatal(err)
	}
	p.has("/", "10 seats left", "left of 15")
	for _, wrong := range []string{"", "0", "-3", "x", "99999999"} {
		if status, text := p.send("POST", "/seats", url.Values{"seats": {wrong}}); status != 400 || !strings.Contains(text, "Enter how many seats") || !strings.Contains(text, "10 seats left") {
			t.Fatalf("%q: %d %s", wrong, status, text)
		}
	}

	all := p.has("/teams", ">Linda<", "linda@example.com", "&lt;b&gt;Omar", "Today")
	one := p.has("/teams/"+string(linda.ID), "Linda’s team", "Linda’s friend has an open invitation from Linda")
	if text := all + one; strings.Contains(text, secret) || strings.Contains(text, "Kei") || strings.Contains(text, "<b>Omar") || strings.Contains(text, "hash") {
		t.Fatal(text)
	}
	if text := p.has("/teams?find=LINDA@", ">Linda<"); strings.Contains(text, "Omar") {
		t.Fatal(text)
	}
	p.has("/teams?find=nobody", "Nobody here has")
	for _, path := range []string{"/teams/" + nobody, "/teams/x"} {
		if status, _ := p.send("GET", path, nil); status != 404 {
			t.Fatal(path, status)
		}
	}

	at := "/teams/" + string(linda.ID)
	if status, _ := p.send("POST", at+"/pause", url.Values{"message": {"Write to us.\r\n<i>Soon"}}); status != 303 {
		t.Fatal(status)
	}
	if v, err := p.app.Access.Paused(t.Context(), linda.ID); err != nil || v == nil || v.Message != "Write to us.\n<i>Soon" {
		t.Fatal(v, err)
	}
	if v, err := p.app.Access.Paused(t.Context(), omar.ID); err != nil || v != nil {
		t.Fatal(v, err)
	}
	p.has(at, "This team is paused", "&lt;i&gt;Soon")
	p.has("/teams", "Paused today")
	p.send("POST", at+"/resume", nil)
	p.has(at, "Pause this team")
	if status, text := p.send("POST", at+"/pause", url.Values{"message": {strings.Repeat("x", 501)}}); status != 400 || !strings.Contains(text, "can’t be longer") {
		t.Fatal(status, text)
	}
	for _, id := range []string{nobody, "x"} {
		if status, _ := p.send("POST", "/teams/"+id+"/pause", nil); status != 404 {
			t.Fatal(id, status)
		}
	}
}

const nobody = "0197b2c4-5d6e-7f80-9a1b-2c3d4e5f6071"

// There is no sign-in, so another website must not get at it through the browser.
func TestOnlyItself(t *testing.T) {
	p := open(t)
	for host, want := range map[string]int{"localhost:8099": 200, "127.0.0.1": 200, "[::1]:8099": 200, "Admin.example.com": 200, "evil.example.com": 421, "localhost.evil.com:8099": 421, "": 421} {
		if status, _ := p.send("GET", "/", nil, func(r *http.Request) { r.Host = host }); status != want {
			t.Errorf("%q: %d", host, status)
		}
	}
	for _, h := range [][2]string{{"Origin", "https://evil.example.com"}, {"Sec-Fetch-Site", "cross-site"}, {"Sec-Fetch-Site", "same-site"}, {"Origin", "null"}} {
		if status, _ := p.send("POST", "/seats", url.Values{"seats": {"5"}}, func(r *http.Request) { r.Header.Set(h[0], h[1]) }); status != 403 {
			t.Errorf("%v: %d", h, status)
		}
	}
	p.has("/", "No limit on seats")
}

func TestHealth(t *testing.T) {
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, `{"version":"1.2.3"}`) }))
	defer up.Close()
	p := open(t)
	text := p.has("/health", "Doesn’t answer at http://localhost:1", "Something to look at", "free")
	if !strings.Contains(text, "Database") {
		t.Fatal(text)
	}
	p.app.Config.URL = up.URL
	s, err := New(p.app, nil)
	if err != nil {
		t.Fatal(err)
	}
	p.h = s.Handler()
	p.has("/health", "Version 1.2.3")
}

func TestDays(t *testing.T) {
	now := time.Now()
	for _, x := range []struct {
		at   time.Time
		want string
	}{{now, "Today"}, {now.AddDate(0, 0, -1), "Yesterday"}, {time.Date(2020, 2, 3, 12, 0, 0, 0, time.Local), "Feb 3, 2020"}} {
		if got := day(x.at); got != x.want {
			t.Errorf("%v: %s", x.at, got)
		}
	}
	if day((*time.Time)(nil)) != "Never" || percent(0, 5) != 1 || percent(5<<20, 5) != 100 || mb(1) != 1 || size(5<<30) != "5.0 GB" {
		t.Error("wrong")
	}
}

func TestOthersCantMeasure(t *testing.T) {
	p := open(t)
	for _, x := range []struct {
		site, mode, path string
		want             int
	}{
		{"cross-site", "no-cors", "/teams", 403}, {"same-site", "cors", "/teams", 403}, {"cross-site", "navigate", "/teams?find=linda", 403},
		{"cross-site", "navigate", "/teams", 200}, {"same-origin", "navigate", "/teams?find=linda", 200}, {"none", "navigate", "/teams?find=linda", 200},
	} {
		if status, _ := p.send("GET", x.path, nil, func(r *http.Request) {
			r.Header.Set("Sec-Fetch-Site", x.site)
			r.Header.Set("Sec-Fetch-Mode", x.mode)
		}); status != x.want {
			t.Errorf("%+v: %d", x, status)
		}
	}
}

func TestPrivate(t *testing.T) {
	for _, a := range []string{"127.0.0.1:8099", "localhost:1", "[::1]:1", "10.0.0.5:1", "192.168.1.2:1", "100.101.1.2:1", "[fd00::1]:1"} {
		if err := Private(a); err != nil {
			t.Error(a, err)
		}
	}
	for _, a := range []string{":8099", "0.0.0.0:8099", "[::]:8099", "[::ffff:0.0.0.0]:1", "203.0.113.5:1", "[2001:db8::1]:1", "example.com:1", "8099"} {
		if Private(a) == nil {
			t.Error(a)
		}
	}
}
