package app_test

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/ubermuda/boardie/internal/config"
	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/updates"
)

type seen struct {
	Daily     bool
	CheckedAt *time.Time
	Latest    *struct{ Version, URL, Notes string }
	Newer     bool
}

// github stands in for GitHub. It fails the test when a request says anything
// about the install.
func github(t *testing.T) (address string, answer *atomic.Value, asked *atomic.Int32) {
	answer, asked = &atomic.Value{}, &atomic.Int32{}
	answer.Store("404")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked.Add(1)
		if ua := r.UserAgent(); ua != "boardie" || r.URL.RawQuery != "" || r.ContentLength > 0 || r.Header.Get("Cookie") != "" || r.Header.Get("Referer") != "" {
			t.Errorf("the request says too much: %v %v", r.URL, r.Header)
		}
		switch a := answer.Load().(string); a {
		case "404":
			http.Error(w, "{}", 404)
		case "403":
			http.Error(w, "{}", 403)
		case "junk":
			fmt.Fprint(w, "<html>")
		default:
			fmt.Fprintf(w, `{"tag_name":%q,"html_url":"https://github.com/x/releases/%s","body":"Faster **boards**\r\n\r\n<!-- Release notes generated using x -->\r\n\r\n## What's Changed","published_at":"2026-12-24T10:00:00Z"}`, a, a)
		}
	}))
	t.Cleanup(srv.Close)
	return srv.URL, answer, asked
}

func TestCheckForUpdates(t *testing.T) {
	url, answer, asked := github(t)
	in := start(t, func(c *config.Config) { c.Releases = url })
	me := in.setUp()
	var v seen
	me.ok("GET", "/api/v1/updates", nil, &v)
	if v.Daily || v.CheckedAt != nil || asked.Load() != 0 {
		t.Fatalf("a new install looks for updates on its own: %+v, asked %d", v, asked.Load())
	}
	for _, bad := range []string{"403", "junk", "latest"} {
		answer.Store(bad)
		if b := me.fails(424, "POST", "/api/v1/updates/check", nil); !strings.Contains(b, "GitHub") {
			t.Fatal(b)
		}
	}
	answer.Store("404")
	me.ok("POST", "/api/v1/updates/check", nil, &v)
	if v.Latest != nil || v.CheckedAt == nil {
		t.Fatalf("nothing released: %+v", v)
	}
	n := asked.Load()
	me.ok("POST", "/api/v1/updates/check", nil, &v)
	if asked.Load() != n {
		t.Fatal("two clicks asked twice")
	}

	agent, _ := in.agent(me, "Script")
	agent.fails(403, "POST", "/api/v1/updates/check", nil)
	agent.fails(403, "PATCH", "/api/v1/updates", map[string]any{"daily": true})
	in.from(outside).fails(401, "GET", "/api/v1/updates", nil)
}

func TestCheckOffline(t *testing.T) {
	in := start(t, func(c *config.Config) { c.Releases = "http://127.0.0.1:1" })
	if b := in.setUp().fails(424, "POST", "/api/v1/updates/check", nil); !strings.Contains(b, "internet connection") {
		t.Fatal(b)
	}
}

func TestUpdateMessage(t *testing.T) {
	url, answer, _ := github(t)
	in := start(t)
	in.setUp()
	owner := func() core.ID { a, _ := in.app.Access.Account(t.Context()); return a.OwnerID }()
	on := func(version string) *updates.Service {
		return updates.New(in.app.DB, in.app.DB, in.app.DB, func(ctx context.Context) (core.ID, error) { return owner, nil }, version, url)
	}
	told := func(s *updates.Service) string {
		t.Helper()
		n, err := s.Notice(t.Context())
		if err != nil {
			t.Fatal(err)
		}
		if n == nil {
			return ""
		}
		return n.Version
	}
	old := func() { // as if the last check was yesterday
		st, _ := in.app.DB.Updates(t.Context())
		at := time.Now().Add(-25 * time.Hour)
		st.CheckedAt = &at
		if err := in.app.DB.SaveUpdates(t.Context(), st); err != nil {
			t.Fatal(err)
		}
	}
	wait := func(s *updates.Service, want string) {
		t.Helper()
		for range 200 {
			if told(s) == want {
				return
			}
			time.Sleep(10 * time.Millisecond)
		}
		t.Fatalf("the message is about %q, not %q", told(s), want)
	}

	events := in.from(outside)
	events.ok("POST", "/api/v1/session", map[string]any{"email": email, "password": password}, nil)
	stream := events.follow("")
	answer.Store("v0.10.0")
	s := on("0.9.0")
	go s.Run(t.Context())
	time.Sleep(50 * time.Millisecond)
	if told(s) != "" {
		t.Fatal("it looked while the daily check is off")
	}
	if _, err := s.SetDaily(t.Context(), true); err != nil {
		t.Fatal(err)
	}
	wait(s, "0.10.0")
	if st, err := in.app.DB.Updates(t.Context()); err != nil || st.Latest.Notes != "Faster **boards**" {
		t.Fatalf("the notes have more than what was written: %+v, %v", st.Latest, err)
	}
	if e := next(t, stream); !strings.Contains(e.data, `"kind":"update"`) || !strings.Contains(e.data, "0.10.0") {
		t.Fatalf("open pages hear %s", e.data)
	}
	if told(on("0.10.0")) != "" || told(on("0.11.0")) != "" || told(on("0.10.0+3")) != "" || told(on("")) != "" {
		t.Fatal("a version that isn’t older is told to update")
	}
	if told(on("0.9.0+3")) == "" {
		t.Fatal("changes after an older release aren’t told about the new one")
	}
	if told(on("0.10.0-beta.1")) == "" {
		t.Fatal("a beta isn’t told about the release")
	}
	if err := s.Dismiss(t.Context(), "0.10.0"); err != nil {
		t.Fatal(err)
	}
	if e := next(t, stream); told(s) != "" || strings.Contains(e.data, `"value"`) {
		t.Fatalf("dismissing: %s", e.data)
	}
	// The same version stays quiet, and the next one doesn't.
	old()
	s = on("0.9.0")
	go s.Run(t.Context())
	time.Sleep(200 * time.Millisecond)
	if told(s) != "" {
		t.Fatal("the message came back")
	}
	old()
	answer.Store("v0.11.0")
	s = on("0.9.0")
	go s.Run(t.Context())
	wait(s, "0.11.0")
	if _, err := s.Check(t.Context()); err != nil || told(s) != "" {
		t.Fatal("whoever clicks the button has seen the answer", err)
	}
}
